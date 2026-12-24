namespace TeleVault.ElevateWorker.Actions;

internal static class AdminStatusQueryAction
{
    public static AdminStatusSnapshot Query(ushort port)
    {
        var (running, mode, maxBytes) = WebClientServiceAction.QueryStatus();
        return new AdminStatusSnapshot
        {
            WebClientRunning = running,
            WebClientStartMode = mode,
            WebClientMaxFileSizeBytes = maxBytes,
            FirewallRulePresent = FirewallLoopbackAction.IsRulePresent(),
            ContextMenuRegistered = ExplorerContextMenuAction.IsRegistered()
        };
    }
}
