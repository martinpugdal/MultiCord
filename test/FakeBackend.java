import io.netty.buffer.ByteBuf;
import io.netty.buffer.Unpooled;
import net.md_5.bungee.protocol.ProtocolConstants;
import net.md_5.bungee.protocol.data.Property;
import net.md_5.bungee.protocol.packet.Handshake;
import net.md_5.bungee.protocol.packet.LoginRequest;
import net.md_5.bungee.protocol.packet.LoginSuccess;

import java.io.DataInputStream;
import java.io.DataOutputStream;
import java.io.IOException;
import java.net.InetSocketAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.util.UUID;

/**
 * Minimal stand-in for a Minecraft backend server.
 *
 * Its only job is to be the observer at the end of the proxy chain: BungeeCord
 * forwards the player's identity in the handshake, so whatever this server reads
 * off the wire is exactly what survived the chain.
 *
 * It answers with LoginSuccess and nothing more. For protocol >= 1.20.2
 * BungeeCord's ServerConnector cuts straight through on LoginSuccess, so the
 * player is considered connected without a JoinGame packet.
 *
 * Usage: FakeBackend <port> <protocolVersion> <reportFile>
 */
public final class FakeBackend
{

    public static void main(String[] args) throws Exception
    {
        int port = Integer.parseInt( args[0] );
        int version = Integer.parseInt( args[1] );
        String report = args[2];

        ServerSocket server = new ServerSocket();
        server.setReuseAddress( true );
        server.bind( new InetSocketAddress( "127.0.0.1", port ) );
        System.out.println( "FAKE-BACKEND listening on 127.0.0.1:" + port );

        while ( true )
        {
            Socket socket = server.accept();
            Thread t = new Thread( () -> handle( socket, version, report ) );
            t.setDaemon( true );
            t.start();
        }
    }

    private static void handle(Socket socket, int version, String report)
    {
        try ( socket )
        {
            socket.setSoTimeout( 10000 );
            DataInputStream in = new DataInputStream( socket.getInputStream() );
            DataOutputStream out = new DataOutputStream( socket.getOutputStream() );

            // handshake
            ByteBuf handshakeFrame = readFrame( in );
            if ( handshakeFrame == null )
            {
                return;
            }
            handshakeFrame.readByte(); // id
            Handshake handshake = new Handshake();
            handshake.read( handshakeFrame, ProtocolConstants.Direction.TO_SERVER, version );
            handshakeFrame.release();

            // login request
            ByteBuf loginFrame = readFrame( in );
            if ( loginFrame == null )
            {
                return;
            }
            loginFrame.readByte(); // id
            LoginRequest login = new LoginRequest();
            login.read( loginFrame, ProtocolConstants.Direction.TO_CLIENT, version );
            loginFrame.release();

            String host = handshake.getHost();
            String name = login.getData();

            System.out.println( "FAKE-BACKEND handshake host = " + host.replace( "\0", "<NUL>" ) );
            System.out.println( "FAKE-BACKEND login name    = " + name );

            writeReport( report, host, name );

            // answer with LoginSuccess
            UUID backendUuid = UUID.nameUUIDFromBytes( ( "Backend:" + name ).getBytes() );
            LoginSuccess success = new LoginSuccess( backendUuid, name, new Property[0], UUID.randomUUID(), (byte) 0 );
            writePacket( out, 0x02, version, success );

            // hold the connection so the chain stays up while the test reads the report
            Thread.sleep( 8000 );
        } catch ( Exception ex )
        {
            System.out.println( "FAKE-BACKEND forbindelse sluttede: " + ex );
        }
    }

    private static synchronized void writeReport(String path, String host, String name) throws IOException
    {
        try ( java.io.PrintWriter w = new java.io.PrintWriter( path, "UTF-8" ) )
        {
            w.println( "host=" + host.replace( "\0", "<NUL>" ) );
            w.println( "name=" + name );
        }
    }

    private static void writePacket(DataOutputStream out, int id, int version, net.md_5.bungee.protocol.DefinedPacket packet) throws IOException
    {
        ByteBuf payload = Unpooled.buffer();
        packet.write( payload, ProtocolConstants.Direction.TO_CLIENT, version );

        ByteBuf frame = Unpooled.buffer();
        frame.writeByte( id );
        frame.writeBytes( payload );
        payload.release();

        writeVarInt( out, frame.readableBytes() );
        byte[] bytes = new byte[frame.readableBytes()];
        frame.readBytes( bytes );
        frame.release();

        out.write( bytes );
        out.flush();
    }

    private static ByteBuf readFrame(DataInputStream in) throws IOException
    {
        int length = 0;
        int shift = 0;
        int b;
        do
        {
            b = in.read();
            if ( b == -1 )
            {
                return null;
            }
            length |= ( b & 0x7F ) << shift;
            shift += 7;
        } while ( ( b & 0x80 ) != 0 );

        byte[] data = new byte[length];
        in.readFully( data );
        return Unpooled.wrappedBuffer( data );
    }

    private static void writeVarInt(DataOutputStream out, int value) throws IOException
    {
        do
        {
            int part = value & 0x7F;
            value >>>= 7;
            out.writeByte( value != 0 ? ( part | 0x80 ) : part );
        } while ( value != 0 );
    }
}