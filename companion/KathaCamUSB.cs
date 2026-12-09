using System;
using System.Collections.Generic;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Threading;
using System.Xml;

internal static class KathaCamUSB
{
    private const int MuxPort = 27015;
    private const ushort PhonePort = 8766;
    private const int ChunkSize = 7 * 188;
    private static volatile bool stopping;
    private static volatile TcpClient activeTunnel;
    private static readonly ManualResetEvent stopSignal = new ManualResetEvent(false);

    private sealed class Device
    {
        public uint Id;
        public string Serial;
    }

    public static int Main(string[] args)
    {
        string serial = null;
        int obsPort = 9000;
        bool listOnly = false;
        for (int i = 0; i < args.Length; i++)
        {
            if (args[i] == "--list") listOnly = true;
            else if (args[i] == "--device" && i + 1 < args.Length) serial = args[++i];
            else if (args[i] == "--port" && i + 1 < args.Length &&
                     Int32.TryParse(args[++i], out obsPort) && obsPort >= 1 && obsPort <= 65535) { }
            else
            {
                Console.WriteLine("KathaCamUSB.exe [--list] [--device USB-serial] [--port 9000]");
                return args[i] == "--help" ? 0 : 2;
            }
        }

        if (listOnly)
        {
            try
            {
                List<Device> devices = Devices();
                foreach (Device device in devices) Console.WriteLine(device.Serial);
                if (devices.Count == 0) Console.WriteLine("No USB iPhone found. Unlock it and tap Trust.");
                return devices.Count > 0 ? 0 : 1;
            }
            catch (IOException error) { Console.Error.WriteLine(error.Message); return 1; }
            catch (SocketException error) { Console.Error.WriteLine(error.Message); return 1; }
        }

        Console.CancelKeyPress += delegate(object sender, ConsoleCancelEventArgs e)
        {
            e.Cancel = true;
            stopping = true;
            stopSignal.Set();
            TcpClient tunnel = activeTunnel;
            if (tunnel != null) tunnel.Close();
        };
        Console.WriteLine("Katha Camera USB relay → OBS on UDP 127.0.0.1:{0}. Ctrl+C to stop.", obsPort);
        string last = null;
        while (!stopping)
        {
            try
            {
                List<Device> devices = Devices();
                Device selected = SelectDevice(devices, serial);
                using (TcpClient tunnel = ConnectPhone(selected.Id))
                using (UdpClient output = new UdpClient(AddressFamily.InterNetwork))
                {
                    activeTunnel = tunnel;
                    last = "USB connected. Waiting for camera video.";
                    Console.WriteLine(last);
                    Relay(tunnel.GetStream(), output, new IPEndPoint(IPAddress.Loopback, obsPort));
                    activeTunnel = null;
                    if (!stopping) throw new IOException("USB disconnected. Reconnecting…");
                }
            }
            catch (Exception error)
            {
                if (!(error is IOException) && !(error is SocketException)
                    && !(error is ObjectDisposedException)) throw;
                if (!stopping && last != error.Message) Console.WriteLine(error.Message);
                last = error.Message;
            }
            finally { activeTunnel = null; }
            stopSignal.WaitOne(750);
        }
        return 0;
    }

    private static void Relay(Stream input, UdpClient output, IPEndPoint endpoint)
    {
        byte[] packet = new byte[ChunkSize];
        bool reported = false;
        while (!stopping)
        {
            int length = ReadUpTo(input, packet, 0, packet.Length);
            if (length == 0) break;
            int fullTSPackets = length - length % 188;
            if (fullTSPackets == 0) break;
            output.Send(packet, fullTSPackets, endpoint);
            if (!reported)
            {
                Console.WriteLine("Receiving MPEG-TS over USB and sending it unchanged to OBS.");
                reported = true;
            }
        }
    }

    private static Device SelectDevice(List<Device> devices, string serial)
    {
        if (serial != null)
        {
            foreach (Device device in devices)
                if (String.Equals(device.Serial, serial, StringComparison.OrdinalIgnoreCase)) return device;
            throw new IOException("The selected iPhone is not attached by USB.");
        }
        if (devices.Count == 1) return devices[0];
        if (devices.Count > 1) throw new IOException("Multiple USB devices. Use --list, then --device USB-serial.");
        throw new IOException("No USB iPhone found. Use a data cable, unlock the iPhone, and tap Trust.");
    }

    private static List<Device> Devices()
    {
        using (TcpClient client = OpenService())
        {
            XmlNode answer = Exchange(client.GetStream(), "ListDevices", "");
            XmlNode list = Property(answer, "DeviceList");
            if (list == null || list.Name != "array")
                throw new IOException("Apple Mobile Device Service did not return the USB device list.");
            List<Device> devices = new List<Device>();
            foreach (XmlNode device in list.ChildNodes)
            {
                XmlNode values = Property(device, "Properties");
                if (!String.Equals(Value(values, "ConnectionType"), "USB",
                                   StringComparison.OrdinalIgnoreCase)) continue;
                uint id;
                string serial = Value(values, "SerialNumber");
                if (UInt32.TryParse(Value(device, "DeviceID"), out id) && !String.IsNullOrEmpty(serial))
                    devices.Add(new Device { Id = id, Serial = serial });
            }
            return devices;
        }
    }

    private static TcpClient ConnectPhone(uint device)
    {
        TcpClient client = OpenService();
        try
        {
            ushort networkPort = unchecked((ushort)IPAddress.HostToNetworkOrder((short)PhonePort));
            string fields = String.Format(
                System.Globalization.CultureInfo.InvariantCulture,
                "<key>DeviceID</key><integer>{0}</integer><key>PortNumber</key><integer>{1}</integer>",
                device, networkPort);
            XmlNode answer = Exchange(client.GetStream(), "Connect", fields);
            if (Value(answer, "MessageType") != "Result" || Value(answer, "Number") != "0")
                throw new IOException("The phone’s relay port is closed. Open Katha Camera, choose USB cable, and leave it in front.");
            client.ReceiveTimeout = 0;
            return client;
        }
        catch { client.Close(); throw; }
    }

    private static TcpClient OpenService()
    {
        TcpClient client = new TcpClient(AddressFamily.InterNetwork);
        try
        {
            IAsyncResult attempt = client.BeginConnect(IPAddress.Loopback, MuxPort, null, null);
            using (WaitHandle wait = attempt.AsyncWaitHandle)
            {
                if (!wait.WaitOne(1500)) throw new SocketException((int)SocketError.TimedOut);
                client.EndConnect(attempt);
            }
            client.NoDelay = true;
            client.ReceiveTimeout = 3000;
            client.SendTimeout = 3000;
            return client;
        }
        catch (SocketException error)
        {
            client.Close();
            throw new IOException("Apple Mobile Device Service is unavailable. Install Apple Devices or iTunes and check that the service is running.", error);
        }
    }

    private static XmlNode Exchange(Stream service, string command, string fields)
    {
        const uint tag = 1;
        string xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><plist version=\"1.0\"><dict>"
            + "<key>MessageType</key><string>" + command + "</string>"
            + "<key>ClientVersionString</key><string>KathaCamUSB 1.0</string>"
            + "<key>ProgName</key><string>KathaCamUSB</string><key>kLibUSBMuxVersion</key><integer>3</integer>"
            + fields + "</dict></plist>";
        byte[] payload = Encoding.UTF8.GetBytes(xml);
        byte[] header = new byte[16];
        Buffer.BlockCopy(BitConverter.GetBytes(16 + payload.Length), 0, header, 0, 4);
        Buffer.BlockCopy(BitConverter.GetBytes(1), 0, header, 4, 4);
        Buffer.BlockCopy(BitConverter.GetBytes(8), 0, header, 8, 4);
        Buffer.BlockCopy(BitConverter.GetBytes(tag), 0, header, 12, 4);
        service.Write(header, 0, header.Length);
        service.Write(payload, 0, payload.Length);
        if (!ReadExact(service, header, 0, header.Length))
            throw new IOException("Apple Mobile Device Service closed the connection.");
        uint length = BitConverter.ToUInt32(header, 0);
        if (length <= 16 || length > 1024 * 1024 || BitConverter.ToUInt32(header, 4) != 1 ||
            BitConverter.ToUInt32(header, 8) != 8 || BitConverter.ToUInt32(header, 12) != tag)
            throw new IOException("Apple Mobile Device Service returned an unexpected response.");
        payload = new byte[(int)length - 16];
        if (!ReadExact(service, payload, 0, payload.Length)) throw new IOException("Incomplete USB service response.");
        try
        {
            XmlDocument document = new XmlDocument { XmlResolver = null };
            using (XmlReader reader = XmlReader.Create(new MemoryStream(payload),
                   new XmlReaderSettings { DtdProcessing = DtdProcessing.Ignore, XmlResolver = null }))
                document.Load(reader);
            XmlNode dictionary = document.SelectSingleNode("/plist/dict");
            if (dictionary != null) return dictionary;
        }
        catch (XmlException error) { throw new IOException("Invalid USB service response.", error); }
        throw new IOException("Invalid USB service response.");
    }

    private static bool ReadExact(Stream input, byte[] buffer, int offset, int count)
    {
        return ReadUpTo(input, buffer, offset, count) == count;
    }

    private static int ReadUpTo(Stream input, byte[] buffer, int offset, int count)
    {
        int total = 0;
        while (count > 0)
        {
            int got = input.Read(buffer, offset, count);
            if (got == 0) break;
            offset += got;
            count -= got;
            total += got;
        }
        return total;
    }

    private static XmlNode Property(XmlNode dictionary, string key)
    {
        if (dictionary == null) return null;
        foreach (XmlNode item in dictionary.ChildNodes)
            if (item.Name == "key" && item.InnerText == key) return item.NextSibling;
        return null;
    }

    private static string Value(XmlNode dictionary, string key)
    {
        XmlNode value = Property(dictionary, key);
        return value == null ? "" : value.InnerText;
    }
}
