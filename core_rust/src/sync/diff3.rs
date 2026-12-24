use crate::sync::scanner::TreeNode;
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum SyncDirection {
    Bidirectional,
    UploadOnly,
    DownloadOnly,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum ConflictChoice {
    KeepLocal,
    KeepRemote,
    KeepBoth,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum SyncActionKind {
    UploadNew,
    UploadUpdate,
    DownloadNew,
    DownloadUpdate,
    DeleteLocal,
    DeleteRemote,
    EnsureLocalDir,
    EnsureRemoteDir,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PlannedSyncOp {
    pub rel_path: String,
    pub action: SyncActionKind,
    pub remote_entry_id: Option<String>,
    pub size_bytes: u64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SyncConflictItem {
    pub rel_path: String,
    pub local_size: u64,
    pub local_mtime: i64,
    pub remote_size: u64,
    pub remote_mtime: i64,
    pub remote_entry_id: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ThreeWayPlan {
    pub operations: Vec<PlannedSyncOp>,
    pub conflicts: Vec<SyncConflictItem>,
    pub synced_baseline_count: usize,
    pub total_deletions: usize,
    pub local_deletions: usize,
    pub remote_deletions: usize,
    pub deletion_ratio: f64,
}

/// Computes a safe 3-way sync plan comparing:
///   1. `local` (current local directory tree)
///   2. `remote` (current remote Telegram virtual tree)
///   3. `synced` (last successfully synced baseline tree)
///
/// Never silently overwrites when both local and remote changed since `synced`.
pub fn compute_three_way_plan(
    local: &BTreeMap<String, TreeNode>,
    remote: &BTreeMap<String, TreeNode>,
    synced: &BTreeMap<String, TreeNode>,
    direction: SyncDirection,
) -> ThreeWayPlan {
    let mut all_paths = BTreeSet::new();
    all_paths.extend(local.keys().cloned());
    all_paths.extend(remote.keys().cloned());
    all_paths.extend(synced.keys().cloned());

    let mut operations = Vec::new();
    let mut conflicts = Vec::new();
    let mut local_deletions = 0usize;
    let mut remote_deletions = 0usize;

    for rel in all_paths {
        let l = local.get(&rel);
        let r = remote.get(&rel);
        let s = synced.get(&rel);

        match (l, r, s) {
            // Unchanged or newly identical
            (Some(ln), Some(rn), _) if nodes_equivalent(ln, rn) => {}

            // Present on both sides, neither in baseline -> modified/created independently
            (Some(ln), Some(rn), None) => {
                if ln.is_dir && rn.is_dir {
                    continue;
                }
                match direction {
                    SyncDirection::UploadOnly => operations.push(PlannedSyncOp {
                        rel_path: rel,
                        action: SyncActionKind::UploadUpdate,
                        remote_entry_id: rn.remote_entry_id.clone(),
                        size_bytes: ln.size_bytes,
                    }),
                    SyncDirection::DownloadOnly => operations.push(PlannedSyncOp {
                        rel_path: rel,
                        action: SyncActionKind::DownloadUpdate,
                        remote_entry_id: rn.remote_entry_id.clone(),
                        size_bytes: rn.size_bytes,
                    }),
                    SyncDirection::Bidirectional => conflicts.push(SyncConflictItem {
                        rel_path: rel,
                        local_size: ln.size_bytes,
                        local_mtime: ln.mtime_unix,
                        remote_size: rn.size_bytes,
                        remote_mtime: rn.mtime_unix,
                        remote_entry_id: rn.remote_entry_id.clone(),
                    }),
                }
            }

            // Present in all three, not equivalent
            (Some(ln), Some(rn), Some(sn)) => {
                if ln.is_dir && rn.is_dir {
                    continue;
                }
                let local_changed = !nodes_equivalent(ln, sn);
                let remote_changed = !nodes_equivalent(rn, sn);
                match (local_changed, remote_changed, direction) {
                    (true, false, SyncDirection::Bidirectional | SyncDirection::UploadOnly) => {
                        operations.push(PlannedSyncOp {
                            rel_path: rel,
                            action: SyncActionKind::UploadUpdate,
                            remote_entry_id: rn.remote_entry_id.clone(),
                            size_bytes: ln.size_bytes,
                        });
                    }
                    (false, true, SyncDirection::Bidirectional | SyncDirection::DownloadOnly) => {
                        operations.push(PlannedSyncOp {
                            rel_path: rel,
                            action: SyncActionKind::DownloadUpdate,
                            remote_entry_id: rn.remote_entry_id.clone(),
                            size_bytes: rn.size_bytes,
                        });
                    }
                    (true, true, SyncDirection::Bidirectional) => {
                        conflicts.push(SyncConflictItem {
                            rel_path: rel,
                            local_size: ln.size_bytes,
                            local_mtime: ln.mtime_unix,
                            remote_size: rn.size_bytes,
                            remote_mtime: rn.mtime_unix,
                            remote_entry_id: rn.remote_entry_id.clone(),
                        });
                    }
                    (true, true, SyncDirection::UploadOnly) => operations.push(PlannedSyncOp {
                        rel_path: rel,
                        action: SyncActionKind::UploadUpdate,
                        remote_entry_id: rn.remote_entry_id.clone(),
                        size_bytes: ln.size_bytes,
                    }),
                    (true, true, SyncDirection::DownloadOnly) => operations.push(PlannedSyncOp {
                        rel_path: rel,
                        action: SyncActionKind::DownloadUpdate,
                        remote_entry_id: rn.remote_entry_id.clone(),
                        size_bytes: rn.size_bytes,
                    }),
                    _ => {}
                }
            }

            // New local item only
            (Some(ln), None, None) => {
                if direction != SyncDirection::DownloadOnly {
                    operations.push(PlannedSyncOp {
                        rel_path: rel,
                        action: if ln.is_dir {
                            SyncActionKind::EnsureRemoteDir
                        } else {
                            SyncActionKind::UploadNew
                        },
                        remote_entry_id: None,
                        size_bytes: ln.size_bytes,
                    });
                }
            }

            // New remote item only
            (None, Some(rn), None) => {
                if direction != SyncDirection::UploadOnly {
                    operations.push(PlannedSyncOp {
                        rel_path: rel,
                        action: if rn.is_dir {
                            SyncActionKind::EnsureLocalDir
                        } else {
                            SyncActionKind::DownloadNew
                        },
                        remote_entry_id: rn.remote_entry_id.clone(),
                        size_bytes: rn.size_bytes,
                    });
                }
            }

            // Deleted remotely since baseline
            (Some(ln), None, Some(sn)) => {
                let local_changed = !nodes_equivalent(ln, sn);
                if local_changed && direction == SyncDirection::Bidirectional {
                    conflicts.push(SyncConflictItem {
                        rel_path: rel,
                        local_size: ln.size_bytes,
                        local_mtime: ln.mtime_unix,
                        remote_size: 0,
                        remote_mtime: 0,
                        remote_entry_id: None,
                    });
                } else if direction != SyncDirection::UploadOnly {
                    local_deletions += 1;
                    operations.push(PlannedSyncOp {
                        rel_path: rel,
                        action: SyncActionKind::DeleteLocal,
                        remote_entry_id: None,
                        size_bytes: ln.size_bytes,
                    });
                }
            }

            // Deleted locally since baseline
            (None, Some(rn), Some(sn)) => {
                let remote_changed = !nodes_equivalent(rn, sn);
                if remote_changed && direction == SyncDirection::Bidirectional {
                    conflicts.push(SyncConflictItem {
                        rel_path: rel,
                        local_size: 0,
                        local_mtime: 0,
                        remote_size: rn.size_bytes,
                        remote_mtime: rn.mtime_unix,
                        remote_entry_id: rn.remote_entry_id.clone(),
                    });
                } else if direction != SyncDirection::DownloadOnly {
                    remote_deletions += 1;
                    operations.push(PlannedSyncOp {
                        rel_path: rel,
                        action: SyncActionKind::DeleteRemote,
                        remote_entry_id: rn.remote_entry_id.clone(),
                        size_bytes: rn.size_bytes,
                    });
                }
            }

            // Deleted on both sides -> baseline cleanup only
            (None, None, Some(_)) | (None, None, None) => {}
        }
    }

    let total_deletions = local_deletions + remote_deletions;
    let baseline = synced.len();
    let deletion_ratio = if baseline == 0 {
        0.0
    } else {
        total_deletions as f64 / baseline as f64
    };

    ThreeWayPlan {
        operations,
        conflicts,
        synced_baseline_count: baseline,
        total_deletions,
        local_deletions,
        remote_deletions,
        deletion_ratio,
    }
}

/// Applies explicit user conflict resolutions into concrete sync operations.
pub fn apply_conflict_choices(
    plan: &mut ThreeWayPlan,
    choices: &[(String, ConflictChoice)],
) {
    for (rel_path, choice) in choices {
        if let Some(pos) = plan.conflicts.iter().position(|c| &c.rel_path == rel_path) {
            let conflict = plan.conflicts.remove(pos);
            match choice {
                ConflictChoice::KeepLocal => {
                    if conflict.local_size == 0 && conflict.local_mtime == 0 {
                        plan.remote_deletions += 1;
                        plan.total_deletions += 1;
                        plan.operations.push(PlannedSyncOp {
                            rel_path: conflict.rel_path,
                            action: SyncActionKind::DeleteRemote,
                            remote_entry_id: conflict.remote_entry_id,
                            size_bytes: conflict.remote_size,
                        });
                    } else {
                        plan.operations.push(PlannedSyncOp {
                            rel_path: conflict.rel_path,
                            action: SyncActionKind::UploadUpdate,
                            remote_entry_id: conflict.remote_entry_id,
                            size_bytes: conflict.local_size,
                        });
                    }
                }
                ConflictChoice::KeepRemote => {
                    if conflict.remote_size == 0 && conflict.remote_mtime == 0 {
                        plan.local_deletions += 1;
                        plan.total_deletions += 1;
                        plan.operations.push(PlannedSyncOp {
                            rel_path: conflict.rel_path,
                            action: SyncActionKind::DeleteLocal,
                            remote_entry_id: None,
                            size_bytes: conflict.local_size,
                        });
                    } else {
                        plan.operations.push(PlannedSyncOp {
                            rel_path: conflict.rel_path,
                            action: SyncActionKind::DownloadUpdate,
                            remote_entry_id: conflict.remote_entry_id,
                            size_bytes: conflict.remote_size,
                        });
                    }
                }
                ConflictChoice::KeepBoth => {
                    // Rename remote download side via conflict suffix and upload local copy
                    let conflict_copy = format!("{}.conflict-remote", conflict.rel_path);
                    if conflict.remote_entry_id.is_some() {
                        plan.operations.push(PlannedSyncOp {
                            rel_path: conflict_copy,
                            action: SyncActionKind::DownloadNew,
                            remote_entry_id: conflict.remote_entry_id.clone(),
                            size_bytes: conflict.remote_size,
                        });
                    }
                    if conflict.local_mtime > 0 || conflict.local_size > 0 {
                        plan.operations.push(PlannedSyncOp {
                            rel_path: conflict.rel_path,
                            action: SyncActionKind::UploadUpdate,
                            remote_entry_id: conflict.remote_entry_id,
                            size_bytes: conflict.local_size,
                        });
                    }
                }
            }
        }
    }
    if plan.synced_baseline_count > 0 {
        plan.deletion_ratio = plan.total_deletions as f64 / plan.synced_baseline_count as f64;
    }
}

fn nodes_equivalent(a: &TreeNode, b: &TreeNode) -> bool {
    if a.is_dir != b.is_dir {
        return false;
    }
    if a.is_dir {
        return true;
    }
    if a.size_bytes != b.size_bytes {
        return false;
    }
    match (&a.sha256_hex, &b.sha256_hex) {
        (Some(ha), Some(hb)) => ha == hb,
        _ => a.mtime_unix == b.mtime_unix,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn file_node(path: &str, size: u64, mtime: i64, hash: &str) -> TreeNode {
        TreeNode {
            rel_path: path.into(),
            is_dir: false,
            size_bytes: size,
            mtime_unix: mtime,
            sha256_hex: Some(hash.into()),
            remote_entry_id: Some(format!("rem-{path}")),
        }
    }

    #[test]
    fn detects_conflict_when_both_diverge_from_baseline() {
        let mut local = BTreeMap::new();
        let mut remote = BTreeMap::new();
        let mut synced = BTreeMap::new();

        synced.insert("doc.txt".into(), file_node("doc.txt", 10, 100, "h0"));
        local.insert("doc.txt".into(), file_node("doc.txt", 12, 200, "h_local"));
        remote.insert("doc.txt".into(), file_node("doc.txt", 15, 210, "h_remote"));

        let mut plan = compute_three_way_plan(&local, &remote, &synced, SyncDirection::Bidirectional);
        assert_eq!(plan.conflicts.len(), 1);
        assert!(plan.operations.is_empty());

        apply_conflict_choices(&mut plan, &[("doc.txt".into(), ConflictChoice::KeepBoth)]);
        assert!(plan.conflicts.is_empty());
        assert_eq!(plan.operations.len(), 2);
    }
}
