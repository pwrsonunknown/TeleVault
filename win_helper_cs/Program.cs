using System.IO.Pipes;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using TeleVault.ElevateWorker.Actions;

namespace TeleVault.ElevateWorker;

public sealed class ElevateRequest
{
    public string RequestId { get; set; } = string.Empty;
    public string Action { get; set; } = string.Empty;
    public ElevatePayload Payload { get; set; } = new();
}

public sealed class ElevatePayload
{
    public ushort Port { get; set; } = 8551;
    public ulong WebClientMaxFileSizeBytes { get; set; } = 0xFFFFFFFF;
    public string? TeleVaultExePath { get; set; }
}

public sealed class AdminStatusSnapshot
{
    public bool WebClientRunning { get; set; }
    public string WebClientStartMode { get; set; } = "Unknown";
    public ulong WebClientMaxFileSizeBytes { get; set; }
    public bool FirewallRulePresent { get; set; }
    public bool ContextMenuRegistered { get; set; }
}

public sealed class ElevateResponse
{
    public string RequestId { get; set; } = string.Empty;
    public bool Success { get; set; }
    public string? ErrorCode { get; set; }
    public string Message { get; set; } = string.Empty;
    public AdminStatusSnapshot? Status { get; set; }
}

internal static class Program
{
    private static readonly JsonSerializerOptions JsonOpts = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull
    };

    private static int Main(string[] args)
    {
        string? pipeName = null;
        for (int i = 0; i < args.Length - 1; i++)
        {
            if (args[i] == "--pipe")
            {
                pipeName = args[i + 1];
                break;
            }
        }

        if (string.IsNullOrWhiteSpace(pipeName) || !pipeName.StartsWith("TeleVaultElevate_", StringComparison.Ordinal))
        {
            return 2;
        }

        try
        {
            using var pipe = new NamedPipeClientStream(".", pipeName, PipeDirection.InOut);
            pipe.Connect(5000);

            var reqJson = ReadFrame(pipe);
            var req = JsonSerializer.Deserialize<ElevateRequest>(reqJson, JsonOpts)
                ?? throw new InvalidOperationException("Invalid ElevateRequest payload.");

            var resp = Dispatch(req);
            var respJson = JsonSerializer.SerializeToUtf8Bytes(resp, JsonOpts);
            WriteFrame(pipe, respJson);
            pipe.Flush();
            return resp.Success ? 0 : 1;
        }
        catch
        {
            return 1;
        }
    }

    private static ElevateResponse Dispatch(ElevateRequest req)
    {
        try
        {
            if (req.Payload.Port < 1024)
            {
                throw new ArgumentOutOfRangeException(nameof(req.Payload.Port), "Port must be between 1024 and 65535.");
            }

            string msg = req.Action switch
            {
                "EnableWebClientService" => WebClientServiceAction.EnableAndStart(req.Payload.WebClientMaxFileSizeBytes),
                "ConfigureLoopbackFirewall" => FirewallLoopbackAction.EnsureLoopbackRule(req.Payload.Port),
                "RegisterExplorerContextMenu" => ExplorerContextMenuAction.Register(req.Payload.TeleVaultExePath),
                "UnregisterExplorerContextMenu" => ExplorerContextMenuAction.Unregister(),
                "QueryAdminStatus" => "Status queried.",
                _ => throw new InvalidOperationException($"Unsupported elevated action: {req.Action}")
            };

            return new ElevateResponse
            {
                RequestId = req.RequestId,
                Success = true,
                Message = msg,
                Status = AdminStatusQueryAction.Query(req.Payload.Port)
            };
        }
        catch (Exception ex)
        {
            return new ElevateResponse
            {
                RequestId = req.RequestId,
                Success = false,
                ErrorCode = ex.GetType().Name,
                Message = ex.Message,
                Status = null
            };
        }
    }

    private static byte[] ReadFrame(Stream stream)
    {
        Span<byte> lenBuf = stackalloc byte[4];
        stream.ReadExactly(lenBuf);
        int len = BitConverter.ToInt32(lenBuf);
        if (len <= 0 || len > 1024 * 1024)
        {
            throw new InvalidDataException($"Invalid IPC frame length: {len}");
        }
        byte[] payload = new byte[len];
        stream.ReadExactly(payload);
        return payload;
    }

    private static void WriteFrame(Stream stream, byte[] payload)
    {
        Span<byte> lenBuf = stackalloc byte[4];
        BitConverter.TryWriteBytes(lenBuf, payload.Length);
        stream.Write(lenBuf);
        stream.Write(payload);
    }
}
