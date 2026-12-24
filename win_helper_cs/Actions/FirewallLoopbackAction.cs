namespace TeleVault.ElevateWorker.Actions;

internal static class FirewallLoopbackAction
{
    private const string RuleName = "TeleVault Loopback WebDAV (127.0.0.1)";
    private const int NET_FW_IP_PROTOCOL_TCP = 6;
    private const int NET_FW_RULE_DIR_IN = 1;
    private const int NET_FW_ACTION_ALLOW = 1;
    private const int NET_FW_PROFILE2_ALL = int.MaxValue;

    public static string EnsureLoopbackRule(ushort port)
    {
        Type? policyType = Type.GetTypeFromProgID("HNetCfg.FwPolicy2");
        Type? ruleType = Type.GetTypeFromProgID("HNetCfg.FWRule");
        if (policyType == null || ruleType == null)
        {
            throw new PlatformNotSupportedException("Windows Firewall COM API unavailable.");
        }

        dynamic policy = Activator.CreateInstance(policyType)!;
        dynamic rules = policy.Rules;

        // Remove any stale rule first
        try { rules.Remove(RuleName); } catch { }

        dynamic rule = Activator.CreateInstance(ruleType)!;
        rule.Name = RuleName;
        rule.Description = "Restricts TeleVault WebDAV/Media traffic strictly to 127.0.0.1 loopback.";
        rule.Protocol = NET_FW_IP_PROTOCOL_TCP;
        rule.LocalPorts = port.ToString();
        rule.LocalAddresses = "127.0.0.1";
        rule.RemoteAddresses = "127.0.0.1";
        rule.Direction = NET_FW_RULE_DIR_IN;
        rule.Action = NET_FW_ACTION_ALLOW;
        rule.Profiles = NET_FW_PROFILE2_ALL;
        rule.Enabled = true;

        rules.Add(rule);
        return $"Windows Firewall loopback rule applied for 127.0.0.1:{port}.";
    }

    public static bool IsRulePresent()
    {
        try
        {
            Type? policyType = Type.GetTypeFromProgID("HNetCfg.FwPolicy2");
            if (policyType == null) return false;
            dynamic policy = Activator.CreateInstance(policyType)!;
            dynamic rules = policy.Rules;
            var _ = rules.Item(RuleName);
            return true;
        }
        catch
        {
            return false;
        }
    }
}
