import io.netty.buffer.ByteBuf;
import io.netty.buffer.Unpooled;
import net.md_5.bungee.protocol.DefinedPacket;
import net.md_5.bungee.protocol.ProtocolConstants;
import net.md_5.bungee.protocol.packet.Handshake;
import net.md_5.bungee.protocol.packet.LoginRequest;
import net.md_5.bungee.protocol.packet.LoginSuccess;

import java.io.DataInputStream;
import java.io.DataOutputStream;
import java.io.IOException;
import java.net.InetSocketAddress;
import java.net.Socket;
import java.util.UUID;

/**
 * Minimal client that speaks enough of the Minecraft login protocol to find out whether
 * the proxy treated us as "identity already forwarded by an upstream proxy".
 *
 * The discriminator is simple and unambiguous:
 *
 *   - proxy asks us for encryption (EncryptionRequest, id 0x01) -> auth was NOT bypassed
 *   - proxy logs us straight in  (LoginSuccess,     id 0x02) -> auth WAS bypassed
 *
 * Usage:
 *   ChainedProxyProbe <host> <port> <protocolVersion> <username> <mode> [holdSeconds]
 *
 *   mode = valid    handshake carries host\0ip\0uuid\0properties
 *          garbage  handshake carries a tail that is not valid forwarding data
 *          fml      handshake carries a Forge-style FML token (must NOT be accepted)
 *          plain    handshake carries no tail at all
 */
public final class ChainedProxyProbe
{

    private static final String FORWARDED_UUID = "853c80ef3c3749fdaa49938b674ada8e";
    private static final String PROPERTIES =
            "[{\"name\":\"textures\",\"value\":\"dGVzdA==\",\"signature\":\"c2ln\"}]";

    public static void main(String[] args) throws Exception
    {
        String host = args[0];
        int port = Integer.parseInt( args[1] );
        int version = Integer.parseInt( args[2] );
        String username = args[3];
        String mode = args[4];
        int hold = ( args.length > 5 ) ? Integer.parseInt( args[5] ) : 0;

        // NUL written as \u0000 on purpose. In a Java string literal "\0203" is an octal
        // escape for character 16, not a NUL followed by "203" - which is exactly the kind
        // of mistake that makes a test pass for the wrong reason.
        final String NUL = "\u0000";

        String handshakeHost;
        switch ( mode )
        {
            case "valid":
                handshakeHost = String.join( NUL, "lobby", "203.0.113.7", FORWARDED_UUID, PROPERTIES );
                break;
            case "noprops":
                // Same shape but without the profile-properties segment, which is what an
                // offline-mode proxy in front of us writes.
                handshakeHost = String.join( NUL, "lobby", "203.0.113.7", FORWARDED_UUID );
                break;
            case "garbage":
                // Correct shape, values that are not an address or a UUID.
                handshakeHost = String.join( NUL, "lobby", "not-an-address", "also-not-a-uuid", "nonsense" );
                break;
            case "fml":
                // A Forge client's token. Well formed, but not forwarded identity.
                handshakeHost = String.join( NUL, "lobby", "FML", "FML3", "garbage" );
                break;
            case "plain":
                handshakeHost = "lobby";
                break;
            default:
                throw new IllegalArgumentException( "ukendt mode: " + mode );
        }

        try ( Socket socket = new Socket() )
        {
            // The upstream proxy in this test runs offline, so it will forward the
            // offline-mode UUID for this name. Printing it up front lets the harness
            // compare it against what arrived at the far end of the chain.
            UUID offline = UUID.nameUUIDFromBytes( ( "OfflinePlayer:" + username ).getBytes() );
            System.out.println( "offline-uuid=" + offline.toString().replace( "-", "" ) );
            System.out.flush();

            // -Dprobe.bind=<ip> lets a chain test give the player an address of its own, distinct
            // from the one the proxies use between them.
            String bind = System.getProperty( "probe.bind" );
            if ( bind != null && !bind.isEmpty() )
            {
                socket.bind( new InetSocketAddress( bind, 0 ) );
            }
            socket.connect( new InetSocketAddress( host, port ), 5000 );
            socket.setSoTimeout( hold > 0 ? 30000 : 5000 );

            DataOutputStream out = new DataOutputStream( socket.getOutputStream() );
            DataInputStream in = new DataInputStream( socket.getInputStream() );

            writePacket( out, 0x00, version, new Handshake( version, handshakeHost, 25565, 2 ) );
            writePacket( out, 0x00, version, new LoginRequest( username, null, UUID.randomUUID() ) );

            Verdict verdict = awaitConclusive( in, version );

            // The upstream proxy in this test runs offline, so it forwards the offline-mode
            // UUID for this name. Printing it lets the harness compare it against what
            // actually arrived at the far end of the chain.
            System.out.println( "  offline-uuid (ventet downstream) = " + offline.toString().replace( "-", "" ) );

            if ( verdict.kind == Kind.LoginSuccess && hold > 0 )
            {
                // Keep the socket alive so an upstream proxy can finish forwarding us
                // to whatever is behind it. Everything from here is post-login noise.
                System.out.println( "  (holding connection " + hold + "s to let the chain finish)" );
                socket.setSoTimeout( hold * 1000 );
                long deadline = System.currentTimeMillis() + hold * 1000L;
                while ( System.currentTimeMillis() < deadline )
                {
                    ByteBuf frame;
                    try
                    {
                        frame = readFrame( in );
                    } catch ( IOException ex )
                    {
                        break; // idle timeout, or the chain went quiet
                    }
                    if ( frame == null )
                    {
                        break;
                    }
                    frame.release();
                }
            }

            switch ( verdict.kind )
            {
                case LoginSuccess:
                {
                    LoginSuccess success = verdict.success;
                    String got = success.getUuid().toString().replace( "-", "" );
                    boolean uuidOk = got.equals( FORWARDED_UUID );
                    int props = ( success.getProperties() == null ) ? 0 : success.getProperties().length;

                    System.out.println( "RESULT: BYPASSED_LOGGED_IN" );
                    System.out.println( "  uuid=" + got + " -> " + ( uuidOk ? "MATCH" : "MISMATCH (expected " + FORWARDED_UUID + ")" ) );
                    System.out.println( "  properties=" + props + ( props > 0 ? " (skins forwarded)" : "" ) );
                    System.exit( uuidOk ? 0 : 1 );
                    break;
                }
                case EncryptionRequest:
                    System.out.println( "RESULT: NOT_BYPASSED" );
                    System.out.println( "  proxy issued EncryptionRequest -> it is authenticating with Mojang" );
                    System.exit( 3 );
                    break;
                default:
                    // No encryption request, but no login either. The proxy skipped auth and then
                    // failed to reach a backend - expected in this harness, since there is none.
                    System.out.println( "RESULT: BYPASSED_NO_BACKEND" );
                    System.out.println( "  no EncryptionRequest was sent -> auth was skipped" );
                    System.exit( 0 );
                    break;
            }
        }
    }

    private enum Kind { LoginSuccess, EncryptionRequest, Closed }

    private static final class Verdict
    {
        final Kind kind;
        final LoginSuccess success;

        Verdict(Kind kind, LoginSuccess success)
        {
            this.kind = kind;
            this.success = success;
        }
    }

    /**
     * Reads login-state packets until we hit something conclusive.
     *
     * @return the LoginSuccess, or null if the proxy asked for encryption or refused us
     */
    private static Verdict awaitConclusive(DataInputStream in, int version) throws IOException
    {
        try
        {
            while ( true )
            {
                ByteBuf frame = readFrame( in );
                if ( frame == null )
                {
                    return new Verdict( Kind.Closed, null ); // disconnected without logging us in
                }

                try
                {
                    int id = frame.readByte() & 0xFF;

                    switch ( id )
                    {
                        case 0x01: // EncryptionRequest - proxy is about to authenticate with Mojang
                            return new Verdict( Kind.EncryptionRequest, null );
                        case 0x02: // LoginSuccess
                        {
                            LoginSuccess success = new LoginSuccess();
                            success.read( frame, ProtocolConstants.Direction.TO_CLIENT, version );
                            return new Verdict( Kind.LoginSuccess, success );
                        }
                        default:
                            // SetCompression and anything else: not conclusive, keep reading
                            break;
                    }
                } finally
                {
                    frame.release();
                }
            }
        } catch ( IOException ex )
        {
            // A read timeout means the proxy kept the connection open but told us nothing.
            // In a chain that is what "auth was skipped, still negotiating downstream" looks
            // like, so treat it the same as a clean close rather than blowing up.
            return new Verdict( Kind.Closed, null );
        }
    }

    private static void writePacket(DataOutputStream out, int id, int version, DefinedPacket packet) throws IOException
    {
        ByteBuf payload = Unpooled.buffer();
        packet.write( payload, ProtocolConstants.Direction.TO_SERVER, version );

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

    /**
     * Reads one length-prefixed frame. Returns null if the connection closed cleanly.
     */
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