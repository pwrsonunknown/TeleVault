use crate::runtime::get_runtime;
use crate::api::types::{
    ConflictChoiceDto, ConflictResolutionDto, SyncConflictDto, SyncDirectionDto, SyncMappingDto,
    SyncPlanPreviewDto,
};
use crate::db::repo::SyncMappingRecord;
use crate::sync::diff3::{
    apply_conflict_choices, compute_three_way_plan, ConflictChoice, SyncActionKind, SyncDirection,
};
use crate::sync::guards::evaluate_sync_guards;
use crate::sync::scanner::scan_local_tree;
use anyhow::{anyhow, Result};
use std::path::Path;
use uuid::Uuid;

fn dir_to_str(d: SyncDirectionDto) -> &'static str {
    match d {
        SyncDirectionDto::Bidirectional => "bidirectional",
        SyncDirectionDto::UploadOnly => "upload_only",
        SyncDirectionDto::DownloadOnly => "download_only",
    }
}

fn str_to_dir(s: &str) -> SyncDirectionDto {
    match s {
        "upload_only" => SyncDirectionDto::UploadOnly,
        "download_only" => SyncDirectionDto::DownloadOnly,
        _ => SyncDirectionDto::Bidirectional,
    }
}

fn map_mapping(m: SyncMappingRecord) -> SyncMappingDto {
    SyncMappingDto {
        id: m.id,
        local_path: m.local_path,
        root_id: m.root_id,
        remote_folder_id: m.remote_folder_id,
        direction: str_to_dir(&m.direction),
        last_synced_unix: m.last_synced_unix,
    }
}

pub async fn add_sync_mapping(
    local_path: String,
    root_id: String,
    remote_folder_id: Option<String>,
    direction: SyncDirectionDto,
) -> Result<SyncMappingDto> {
    let rt = get_runtime()?;
    let rec = SyncMappingRecord {
        id: Uuid::new_v4().to_string(),
        local_path,
        root_id,
        remote_folder_id,
        direction: dir_to_str(direction).to_string(),
        last_synced_unix: None,
    };
    rt.repo.insert_sync_mapping(&rec)?;
    Ok(map_mapping(rec))
}

pub async fn list_sync_mappings() -> Result<Vec<SyncMappingDto>> {
    let rt = get_runtime()?;
    Ok(rt
        .repo
        .list_sync_mappings()?
        .into_iter()
        .map(map_mapping)
        .collect())
}

pub async fn run_sync_check(mapping_id: String) -> Result<SyncPlanPreviewDto> {
    let rt = get_runtime()?;
    let mapping = rt
        .repo
        .get_sync_mapping(&mapping_id)?
        .ok_or_else(|| anyhow!("sync mapping not found"))?;

    let local = scan_local_tree(Path::new(&mapping.local_path), false)?;
    let remote = rt
        .repo
        .build_remote_tree(&mapping.root_id, mapping.remote_folder_id.as_deref())?;
    let synced = rt.repo.load_synced_tree(&mapping_id)?;

    let direction = match mapping.direction.as_str() {
        "upload_only" => SyncDirection::UploadOnly,
        "download_only" => SyncDirection::DownloadOnly,
        _ => SyncDirection::Bidirectional,
    };

    let plan = compute_three_way_plan(&local, &remote, &synced, direction);
    let remote_reachable = rt.mtproto.load_api_credentials()?.is_some();
    let report = evaluate_sync_guards(&plan, remote_reachable, false);

    let preview = build_preview(&mapping_id, &plan, &report);
    rt.pending_sync_plans
        .lock()
        .unwrap()
        .insert(mapping_id, plan);
    Ok(preview)
}

pub async fn resolve_sync_conflicts(
    mapping_id: String,
    resolutions: Vec<ConflictResolutionDto>,
) -> Result<SyncPlanPreviewDto> {
    let rt = get_runtime()?;
    let mut plans = rt.pending_sync_plans.lock().unwrap();
    let plan = plans
        .get_mut(&mapping_id)
        .ok_or_else(|| anyhow!("no pending sync plan for mapping {mapping_id}"))?;

    let mapped: Vec<(String, ConflictChoice)> = resolutions
        .into_iter()
        .map(|r| {
            let c = match r.choice {
                ConflictChoiceDto::KeepLocal => ConflictChoice::KeepLocal,
                ConflictChoiceDto::KeepRemote => ConflictChoice::KeepRemote,
                ConflictChoiceDto::KeepBoth => ConflictChoice::KeepBoth,
            };
            (r.rel_path, c)
        })
        .collect();

    apply_conflict_choices(plan, &mapped);
    let report = evaluate_sync_guards(plan, true, false);
    Ok(build_preview(&mapping_id, plan, &report))
}

pub async fn execute_sync_plan(mapping_id: String, confirm_mass_delete: bool) -> Result<()> {
    let rt = get_runtime()?;
    let mapping = rt
        .repo
        .get_sync_mapping(&mapping_id)?
        .ok_or_else(|| anyhow!("sync mapping not found"))?;
    let plan = rt
        .pending_sync_plans
        .lock()
        .unwrap()
        .get(&mapping_id)
        .cloned()
        .ok_or_else(|| anyhow!("run_sync_check before execute_sync_plan"))?;

    let remote_reachable = rt.mtproto.is_authorized().await.unwrap_or(false);
    let report = evaluate_sync_guards(&plan, remote_reachable, confirm_mass_delete);
    if let Some(reason) = report.block_reason {
        return Err(anyhow!(reason));
    }

    for op in &plan.operations {
        match op.action {
            SyncActionKind::EnsureLocalDir => {
                let target = Path::new(&mapping.local_path).join(&op.rel_path);
                std::fs::create_dir_all(target)?;
            }
            SyncActionKind::DeleteLocal => {
                let target = Path::new(&mapping.local_path).join(&op.rel_path);
                if target.is_dir() {
                    let _ = std::fs::remove_dir_all(target);
                } else if target.exists() {
                    let _ = std::fs::remove_file(target);
                }
            }
            SyncActionKind::DeleteRemote => {
                if let Some(eid) = &op.remote_entry_id {
                    rt.repo.delete_entry(eid)?;
                }
            }
            SyncActionKind::UploadNew | SyncActionKind::UploadUpdate => {
                let full_local = Path::new(&mapping.local_path)
                    .join(&op.rel_path)
                    .to_string_lossy()
                    .to_string();
                let _ = rt.transfers.enqueue_upload(
                    full_local,
                    mapping.root_id.clone(),
                    mapping.remote_folder_id.clone(),
                    false,
                    true,
                    None,
                )?;
            }
            SyncActionKind::DownloadNew | SyncActionKind::DownloadUpdate => {
                if let Some(eid) = &op.remote_entry_id {
                    let dest_parent = Path::new(&mapping.local_path)
                        .join(&op.rel_path)
                        .parent()
                        .map(|p| p.to_string_lossy().to_string())
                        .unwrap_or_else(|| mapping.local_path.clone());
                    let _ = rt.transfers.enqueue_download(eid.clone(), dest_parent)?;
                }
            }
            SyncActionKind::EnsureRemoteDir => {}
        }
    }

    let updated_local = scan_local_tree(Path::new(&mapping.local_path), false)?;
    rt.repo.save_synced_tree(&mapping_id, &updated_local)?;
    rt.pending_sync_plans.lock().unwrap().remove(&mapping_id);
    Ok(())
}

fn build_preview(
    mapping_id: &str,
    plan: &crate::sync::diff3::ThreeWayPlan,
    report: &crate::sync::guards::SyncSafetyReport,
) -> SyncPlanPreviewDto {
    let mut uploads = 0u32;
    let mut downloads = 0u32;
    for op in &plan.operations {
        match op.action {
            SyncActionKind::UploadNew | SyncActionKind::UploadUpdate => uploads += 1,
            SyncActionKind::DownloadNew | SyncActionKind::DownloadUpdate => downloads += 1,
            _ => {}
        }
    }
    SyncPlanPreviewDto {
        mapping_id: mapping_id.to_string(),
        uploads,
        downloads,
        local_deletes: plan.local_deletions as u32,
        remote_deletes: plan.remote_deletions as u32,
        deletion_ratio: plan.deletion_ratio,
        requires_mass_delete_confirm: report.requires_mass_delete_confirm,
        paused_remote_offline: report.paused_remote_offline,
        block_reason: report.block_reason.clone(),
        conflicts: plan
            .conflicts
            .iter()
            .map(|c| SyncConflictDto {
                rel_path: c.rel_path.clone(),
                local_size: c.local_size,
                local_mtime: c.local_mtime,
                remote_size: c.remote_size,
                remote_mtime: c.remote_mtime,
            })
            .collect(),
    }
}
