use crate::sync::diff3::ThreeWayPlan;

/// Threshold above which sync pauses and requires explicit user confirmation (>50%).
pub const MASS_DELETION_THRESHOLD: f64 = 0.50;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SyncSafetyReport {
    pub paused_remote_offline: bool,
    pub requires_mass_delete_confirm: bool,
    pub unresolved_conflicts: usize,
    pub block_reason: Option<String>,
}

/// Evaluates safety guards before executing any 3-way sync operations:
/// 1. Offline/unreachable remote tree must NEVER trigger mass local deletions.
/// 2. Unresolved conflicts block automatic execution until KeepLocal/KeepRemote/KeepBoth is chosen.
/// 3. Deleting >50% of the previously synced folder pauses and requires explicit user confirmation.
pub fn evaluate_sync_guards(
    plan: &ThreeWayPlan,
    remote_reachable: bool,
    user_confirmed_mass_delete: bool,
) -> SyncSafetyReport {
    if !remote_reachable {
        return SyncSafetyReport {
            paused_remote_offline: true,
            requires_mass_delete_confirm: false,
            unresolved_conflicts: plan.conflicts.len(),
            block_reason: Some(
                "Remote Telegram folder is unreachable/offline; sync paused to prevent accidental deletions."
                    .to_string(),
            ),
        };
    }

    let requires_mass_delete_confirm =
        plan.synced_baseline_count > 0 && plan.deletion_ratio > MASS_DELETION_THRESHOLD;

    if !plan.conflicts.is_empty() {
        return SyncSafetyReport {
            paused_remote_offline: false,
            requires_mass_delete_confirm,
            unresolved_conflicts: plan.conflicts.len(),
            block_reason: Some(format!(
                "{} conflict(s) require explicit resolution (Keep Local, Keep Remote, or Keep Both).",
                plan.conflicts.len()
            )),
        };
    }

    if requires_mass_delete_confirm && !user_confirmed_mass_delete {
        return SyncSafetyReport {
            paused_remote_offline: false,
            requires_mass_delete_confirm: true,
            unresolved_conflicts: 0,
            block_reason: Some(format!(
                "Mass-deletion guard triggered: {:.1}% ({} of {}) synced items would be deleted.",
                plan.deletion_ratio * 100.0,
                plan.total_deletions,
                plan.synced_baseline_count
            )),
        };
    }

    SyncSafetyReport {
        paused_remote_offline: false,
        requires_mass_delete_confirm,
        unresolved_conflicts: 0,
        block_reason: None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::sync::diff3::{compute_three_way_plan, SyncDirection};
    use crate::sync::scanner::TreeNode;
    use std::collections::BTreeMap;

    #[test]
    fn mass_deletion_guard_triggers_over_50_percent() {
        let mut local = BTreeMap::new();
        let mut remote = BTreeMap::new();
        let mut synced = BTreeMap::new();

        for i in 0..4 {
            let name = format!("f{i}.txt");
            let node = TreeNode {
                rel_path: name.clone(),
                is_dir: false,
                size_bytes: 100,
                mtime_unix: 1000,
                sha256_hex: Some(format!("h{i}")),
                remote_entry_id: Some(format!("id{i}")),
            };
            synced.insert(name.clone(), node.clone());
            remote.insert(name.clone(), node.clone());
            if i == 0 {
                // Keep 1 file locally, delete 3 out of 4 (75% > 50%)
                local.insert(name, node);
            }
        }

        let plan = compute_three_way_plan(&local, &remote, &synced, SyncDirection::Bidirectional);
        assert_eq!(plan.remote_deletions, 3);
        assert!(plan.deletion_ratio > 0.50);

        let guard = evaluate_sync_guards(&plan, true, false);
        assert!(guard.requires_mass_delete_confirm);
        assert!(guard.block_reason.is_some());

        let allowed = evaluate_sync_guards(&plan, true, true);
        assert!(allowed.block_reason.is_none());
    }

    #[test]
    fn offline_remote_pauses_sync() {
        let local = BTreeMap::new();
        let remote = BTreeMap::new();
        let synced = BTreeMap::new();
        let plan = compute_three_way_plan(&local, &remote, &synced, SyncDirection::Bidirectional);
        let guard = evaluate_sync_guards(&plan, false, true);
        assert!(guard.paused_remote_offline);
        assert!(guard.block_reason.is_some());
    }
}
