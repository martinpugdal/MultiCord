import io.netty.buffer.ByteBuf;
import io.netty.buffer.Unpooled;
import java.io.DataInputStream;
import java.io.DataOutputStream;
import java.io.IOException;
import java.net.InetSocketAddress;
import java.net.Socket;
import java.util.UUID;
import net.md_5.bungee.protocol.DefinedPacket;
import net.md_5.bungee.protocol.ProtocolConstants;
import net.md_5.bungee.protocol.packet.Handshake;
import net.md_5.bungee.protocol.packet.LoginRequest;
import net.md_5.bungee.protocol.packet.LoginSuccess;

/**
 * Åbner mange login-forbindelser fra samme adresse og tæller hvor mange der
 * slap igennem, og hvor mange der blev lukket med det samme.
 *
 * Det er den eneste måde at se om guarden faktisk gør noget. Alt indtil nu har
 * kun vist at den starter, og det er ikke det samme som at den afviser.
 *
 * Pakkerne serialiseres med BungeeCords egne protokol-klasser, så
 * LoginRequest automatisk indeholder det UUID-felt som protocol 1.20.2+ kræver.
 * Hånddes serierne manuelt er det let at sende en ubrugbar pakke og så tro at
 * guarden afviser, når det i virkeligheden var decoderen der døde.
 *
 *   GuardProbe <host> <port> <version> <count> <gapMillis> <usernamePrefix> [holdMillis]
 *
 * holdMillis er ventetiden fra forbindelsen er åben til handshaket sendes.
 */
public class GuardProbe
{

    public static void main(String[] args) throws Exception
    {
        String host = args[0];
        int port = Integer.parseInt( args[1] );
        int version = Integer.parseInt( args[2] );
        int count = Integer.parseInt( args[3] );
        long gap = Long.parseLong( args[4] );
        String prefix = args[5];
        long hold = args.length > 6 ? Long.parseLong( args[6] ) : 0L;

        int accepted = 0;
        int refused = 0;
        int errored = 0;

        for ( int i = 0; i < count; i++ )
        {
            try
            {
                if ( attempt( host, port, version, prefix + i, hold ) )
                {
                    accepted++;
                } else
                {
                    refused++;
                }
            } catch ( IOException ex )
            {
                errored++;
                System.out.println( "  #" + i + " fejl: " + ex.getMessage() );
            }

            System.out.flush();
            if ( gap > 0 )
            {
                Thread.sleep( gap );
            }
        }

        System.out.println( "RESULT accepted=" + accepted + " refused=" + refused + " errored=" + errored );
        System.out.flush();
    }

    /**
     * @return true hvis proxyen tog imod os, false hvis den lukkede os
     */
    private static boolean attempt(String host, int port, int version, String username, long hold) throws IOException, InterruptedException
    {
        try ( Socket socket = new Socket() )
        {
            socket.connect( new InetSocketAddress( host, port ), 5000 );
            socket.setSoTimeout( 3000 );

            DataOutputStream out = new DataOutputStream( socket.getOutputStream() );
            DataInputStream in = new DataInputStream( socket.getInputStream() );

            Thread.sleep( hold );
            writePacket( out, 0x00, version, new Handshake( version, "lobby", 25565, 2 ) );
            writePacket( out, 0x00, version, new LoginRequest( username, null, UUID.randomUUID() ) );

            return awaitVerdict( in, version ) == Kind.ACCEPTED;
        }
    }

    private enum Kind
    {

        ACCEPTED, REFUSED
    }

    private static Kind awaitVerdict(DataInputStream in, int version) throws IOException
    {
        try
        {
            while ( true )
            {
                ByteBuf frame = readFrame( in );
                if ( frame == null )
                {
                    // Lukket uden at have logget os ind.
                    return Kind.REFUSED;
                }

                try
                {
                    int id = frame.readByte() & 0xFF;
                    if ( id == 0x01 ) // EncryptionRequest: proxyen er ved at tale med Mojang
                    {
                        return Kind.ACCEPTED;
                    }
                    if ( id == 0x02 ) // LoginSuccess
                    {
                        LoginSuccess success = new LoginSuccess();
                        success.read( frame, ProtocolConstants.Direction.TO_CLIENT, version );
                        return Kind.ACCEPTED;
                    }
                } finally
                {
                    frame.release();
                }
            }
        } catch ( IOException ex )
        {
            // Read-timeout: proxyen holdt forbindelsen åben men sagde intet. Tæller som afvist,
            // for alt hvad testen kan se er det ikke lykkedes at få os ind.
            return Kind.REFUSED;
        }
    }

    private static void writePacket(DataOutputStream out, int packetId, int version, DefinedPacket packet) throws IOException
    {
        ByteBuf payload = Unpooled.buffer();
        packet.write( payload, ProtocolConstants.Direction.TO_SERVER, version );

        ByteBuf frame = Unpooled.buffer();
        frame.writeByte( packetId );
        frame.writeBytes( payload );
        payload.release();

        writeVarInt( out, frame.readableBytes() );
        byte[] bytes = new byte[frame.readableBytes()];
        frame.readBytes( bytes );
        frame.release();

        out.write( bytes );
    }

    private static ByteBuf readFrame(DataInputStream in) throws IOException
    {
        int length = readVarInt( in );
        if ( length <= 0 )
        {
            return null;
        }

        byte[] data = new byte[length];
        in.readFully( data );
        return Unpooled.wrappedBuffer( data );
    }

    private static int readVarInt(DataInputStream in) throws IOException
    {
        int value = 0;
        int position = 0;
        while ( true )
        {
            int b = in.readByte();
            value |= ( b & 0x7F ) << position;
            if ( ( b & 0x80 ) == 0 )
            {
                return value;
            }

            position += 7;
            if ( position >= 32 )
            {
                throw new IOException( "varint for lang" );
            }
        }
    }

    private static void writeVarInt(DataOutputStream out, int value) throws IOException
    {
        while ( true )
        {
            if ( ( value & ~0x7F ) == 0 )
            {
                out.write( value );
                return;
            }

            out.write( ( value & 0x7F ) | 0x80 );
            value >>>= 7;
        }
    }
}