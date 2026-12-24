using System.ComponentModel;
using System.Runtime.InteropServices;
using Microsoft.Win32;

namespace TeleVault.ElevateWorker.Actions;

internal static class WebClientServiceAction
{
    private const uint SC_MANAGER_CONNECT = 0x0001;
    private const uint SERVICE_QUERY_STATUS = 0x0004;
    private const uint SERVICE_CHANGE_CONFIG = 0x0002;
    private const uint SERVICE_START = 0x0010;
    private const uint SERVICE_QUERY_CONFIG = 0x0001;
    private const uint SERVICE_NO_CHANGE = 0xFFFFFFFF;
    private const uint SERVICE_DEMAND_START = 0x00000003;
    private const uint SERVICE_RUNNING = 0x00000004;

    private const string WebClientParamsKey = @"SYSTEM\CurrentControlSet\Services\WebClient\Parameters";

    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern IntPtr OpenSCManagerW(string? lpMachineName, string? lpDatabaseName, uint dwDesiredAccess);

    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern IntPtr OpenServiceW(IntPtr hSCManager, string lpServiceName, uint dwDesiredAccess);

    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool ChangeServiceConfigW(
        IntPtr hService,
        uint dwServiceType,
        uint dwStartType,
        uint dwErrorControl,
        string? lpBinaryPathName,
        string? lpLoadOrderGroup,
        IntPtr lpdwTagId,
        string? lpDependencies,
        string? lpServiceStartName,
        string? lpPassword,
        string? lpDisplayName);

    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool StartServiceW(IntPtr hService, uint dwNumServiceArgs, IntPtr lpServiceArgVectors);

    [DllImport("advapi32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool QueryServiceStatus(IntPtr hService, out SERVICE_STATUS lpServiceStatus);

    [DllImport("advapi32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool CloseServiceHandle(IntPtr hSCObject);

    [StructLayout(LayoutKind.Sequential)]
    private struct SERVICE_STATUS
    {
        public uint dwServiceType;
        public uint dwCurrentState;
        public uint dwControlsAccepted;
        public uint dwWin32ExitCode;
        public uint dwServiceSpecificExitCode;
        public uint dwCheckPoint;
        public uint dwWaitHint;
    }

    public static string EnableAndStart(ulong maxFileSizeBytes)
    {
        IntPtr scm = OpenSCManagerW(null, null, SC_MANAGER_CONNECT);
        if (scm == IntPtr.Zero)
        {
            throw new Win32Exception(Marshal.GetLastWin32Error(), "OpenSCManagerW failed");
        }

        try
        {
            IntPtr svc = OpenServiceW(
                scm,
                "WebClient",
                SERVICE_QUERY_STATUS | SERVICE_QUERY_CONFIG | SERVICE_CHANGE_CONFIG | SERVICE_START);
            if (svc == IntPtr.Zero)
            {
                throw new Win32Exception(Marshal.GetLastWin32Error(), "OpenServiceW(WebClient) failed");
            }

            try
            {
                if (!ChangeServiceConfigW(
                        svc,
                        SERVICE_NO_CHANGE,
                        SERVICE_DEMAND_START,
                        SERVICE_NO_CHANGE,
                        null, null, IntPtr.Zero, null, null, null, null))
                {
                    throw new Win32Exception(Marshal.GetLastWin32Error(), "ChangeServiceConfigW(WebClient) failed");
                }

                if (QueryServiceStatus(svc, out var status) && status.dwCurrentState != SERVICE_RUNNING)
                {
                    if (!StartServiceW(svc, 0, IntPtr.Zero))
                    {
                        int err = Marshal.GetLastWin32Error();
                        if (err != 1056) // ERROR_SERVICE_ALREADY_RUNNING
                        {
                            throw new Win32Exception(err, "StartServiceW(WebClient) failed");
                        }
                    }
                }
            }
            finally
            {
                CloseServiceHandle(svc);
            }
        }
        finally
        {
            CloseServiceHandle(scm);
        }

        // Raise Windows WebClient 50 MB default limit and allow localhost Basic/loopback WebDAV access
        using var reg = Registry.LocalMachine.CreateSubKey(WebClientParamsKey, writable: true);
        if (reg != null)
        {
            uint capped = (uint)Math.Min(maxFileSizeBytes, uint.MaxValue);
            reg.SetValue("FileSizeLimitInBytes", unchecked((int)capped), RegistryValueKind.DWord);
        }

        return "Windows WebClient service enabled and started via native SCM API.";
    }

    public static (bool Running, string StartMode, ulong MaxFileSize) QueryStatus()
    {
        bool running = false;
        string mode = "Unknown";
        IntPtr scm = OpenSCManagerW(null, null, SC_MANAGER_CONNECT);
        if (scm != IntPtr.Zero)
        {
            try
            {
                IntPtr svc = OpenServiceW(scm, "WebClient", SERVICE_QUERY_STATUS);
                if (svc != IntPtr.Zero)
                {
                    try
                    {
                        if (QueryServiceStatus(svc, out var st))
                        {
                            running = st.dwCurrentState == SERVICE_RUNNING;
                            mode = running ? "Running" : "Stopped";
                        }
                    }
                    finally
                    {
                        CloseServiceHandle(svc);
                    }
                }
            }
            finally
            {
                CloseServiceHandle(scm);
            }
        }

        ulong maxBytes = 50_000_000;
        using var reg = Registry.LocalMachine.OpenSubKey(WebClientParamsKey, writable: false);
        if (reg?.GetValue("FileSizeLimitInBytes") is int raw)
        {
            maxBytes = unchecked((uint)raw);
        }
        return (running, mode, maxBytes);
    }
}
