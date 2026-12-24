using Microsoft.Win32;

namespace TeleVault.ElevateWorker.Actions;

internal static class ExplorerContextMenuAction
{
    private const string FileShellKey = @"SOFTWARE\Classes\*\shell\TeleVaultUpload";
    private const string DirShellKey = @"SOFTWARE\Classes\Directory\shell\TeleVaultUpload";

    public static string Register(string? teleVaultExePath)
    {
        if (string.IsNullOrWhiteSpace(teleVaultExePath) || !Path.IsPathRooted(teleVaultExePath) || !File.Exists(teleVaultExePath))
        {
            throw new FileNotFoundException("Valid TeleVault executable path is required to register context menu.", teleVaultExePath);
        }

        string cmd = $"\"{teleVaultExePath}\" --upload \"%1\"";
        WriteVerb(FileShellKey, teleVaultExePath, cmd);
        WriteVerb(DirShellKey, teleVaultExePath, cmd);
        return "Registered Windows File Explorer 'Upload to TeleVault' context menu.";
    }

    public static string Unregister()
    {
        Registry.LocalMachine.DeleteSubKeyTree(FileShellKey, throwOnMissingSubKey: false);
        Registry.LocalMachine.DeleteSubKeyTree(DirShellKey, throwOnMissingSubKey: false);
        return "Removed Windows File Explorer TeleVault context menu.";
    }

    public static bool IsRegistered()
    {
        using var k1 = Registry.LocalMachine.OpenSubKey(FileShellKey, writable: false);
        using var k2 = Registry.LocalMachine.OpenSubKey(DirShellKey, writable: false);
        return k1 != null && k2 != null;
    }

    private static void WriteVerb(string keyPath, string exePath, string command)
    {
        using var root = Registry.LocalMachine.CreateSubKey(keyPath, writable: true)
            ?? throw new UnauthorizedAccessException($"Cannot open HKLM\\{keyPath}");
        root.SetValue(null, "Upload to TeleVault", RegistryValueKind.String);
        root.SetValue("Icon", $"\"{exePath}\",0", RegistryValueKind.String);

        using var cmdKey = root.CreateSubKey("command", writable: true)
            ?? throw new UnauthorizedAccessException($"Cannot open HKLM\\{keyPath}\\command");
        cmdKey.SetValue(null, command, RegistryValueKind.String);
    }
}
