use crate::runtime::get_runtime;
use crate::api::types::{
    DocumentPreviewDto, DriveEntryDto, DriveRootDto, PagedEntriesDto, RootKindDto,
};
use crate::db::repo::{DriveEntryRecord, DriveRootRecord};
use crate::server::doc_preview::parse_document_preview;
use crate::server::router::RemoteByteProvider;
use anyhow::{anyhow, Result};
use chrono::Utc;
use uuid::Uuid;

fn map_root(r: DriveRootRecord) -> DriveRootDto {
    DriveRootDto {
        id: r.id,
        kind: if r.root_kind == "saved_messages" {
            RootKindDto::SavedMessages
        } else {
            RootKindDto::Channel
        },
        title: r.title,
        channel_id: r.channel_id,
        total_bytes: r.total_bytes,
        item_count: r.item_count,
    }
}

fn map_entry(e: DriveEntryRecord, unlocked_deks: &std::collections::HashMap<String, zeroize::Zeroizing<[u8; 32]>>) -> DriveEntryDto {
    let is_locked = e
        .vault_id
        .as_ref()
        .map(|vid| !unlocked_deks.contains_key(vid))
        .unwrap_or(false);
    DriveEntryDto {
        id: e.id,
        root_id: e.root_id,
        parent_id: e.parent_id,
        name: e.name,
        is_dir: e.is_dir,
        size_bytes: e.size_bytes,
        mime_type: e.mime_type,
        sha256_hex: e.sha256_hex,
        modified_unix: e.modified_unix,
        created_unix: e.created_unix,
        vault_id: e.vault_id,
        is_locked,
        is_chunked: e.is_chunked,
        chunk_count: e.chunk_count,
        telegram_msg_id: e.telegram_msg_id,
        has_thumbnail: e.has_thumbnail,
        is_starred: e.is_starred,
        trashed_at: e.trashed_at,
    }
}

pub async fn list_roots() -> Result<Vec<DriveRootDto>> {
    let rt = get_runtime()?;
    Ok(rt.repo.list_roots()?.into_iter().map(map_root).collect())
}

pub async fn create_channel_root(title: String, about: String) -> Result<DriveRootDto> {
    let rt = get_runtime()?;
    let rec = rt
        .mtproto
        .create_private_channel_root(&title, &about)
        .await?;
    Ok(map_root(rec))
}

pub async fn link_channel_root(channel_id: i64) -> Result<DriveRootDto> {
    let rt = get_runtime()?;
    let rec = rt.mtproto.link_existing_channel_root(channel_id).await?;
    Ok(map_root(rec))
}

pub async fn list_folder(
    root_id: String,
    folder_id: Option<String>,
    offset: u32,
    limit: u32,
    query: Option<String>,
) -> Result<PagedEntriesDto> {
    let rt = get_runtime()?;
    let (total_count, rows) = rt.repo.list_folder_paged(
        &root_id,
        folder_id.as_deref(),
        offset,
        limit.min(500),
        query.as_deref(),
    )?;
    let unlocked = rt.mtproto.unlocked_vault_deks.read().unwrap();
    let items = rows.into_iter().map(|e| map_entry(e, &unlocked)).collect();
    Ok(PagedEntriesDto { total_count, items })
}

pub async fn create_virtual_folder(
    root_id: String,
    parent_id: Option<String>,
    name: String,
) -> Result<DriveEntryDto> {
    let rt = get_runtime()?;
    let now = Utc::now().timestamp();
    let rec = DriveEntryRecord {
        id: Uuid::new_v4().to_string(),
        root_id,
        parent_id,
        name,
        is_dir: true,
        size_bytes: 0,
        mime_type: "inode/directory".into(),
        sha256_hex: None,
        modified_unix: now,
        created_unix: now,
        vault_id: None,
        is_chunked: false,
        chunk_count: 1,
        chunk_manifest_json: None,
        telegram_msg_id: None,
        telegram_file_id: None,
        has_thumbnail: false,
        is_starred: false,
        trashed_at: None,
    };
    rt.repo.insert_entry(&rec)?;
    let unlocked = rt.mtproto.unlocked_vault_deks.read().unwrap();
    Ok(map_entry(rec, &unlocked))
}

pub async fn rename_entry(entry_id: String, new_name: String) -> Result<()> {
    let rt = get_runtime()?;
    rt.repo.rename_entry(&entry_id, &new_name)
}

pub async fn move_entry(
    entry_id: String,
    target_root_id: String,
    target_parent_id: Option<String>,
) -> Result<()> {
    let rt = get_runtime()?;
    rt.repo
        .move_entry(&entry_id, &target_root_id, target_parent_id.as_deref())
}

pub async fn delete_entries(entry_ids: Vec<String>) -> Result<()> {
    let rt = get_runtime()?;
    for id in entry_ids {
        rt.repo.delete_entry(&id)?;
    }
    rt.transfers.broadcast_snapshot();
    Ok(())
}

pub async fn delete_entries_permanently(
    entry_ids: Vec<String>,
    also_delete_telegram: bool,
) -> Result<()> {
    let rt = get_runtime()?;
    if also_delete_telegram {
        let by_root = rt.repo.collect_tree_msg_ids(&entry_ids)?;
        for (root_id, msg_ids) in by_root {
            if !msg_ids.is_empty() {
                rt.mtproto.delete_remote_messages(&root_id, &msg_ids).await?;
            }
        }
    }
    for id in entry_ids {
        rt.repo.delete_entry(&id)?;
    }
    rt.transfers.broadcast_snapshot();
    Ok(())
}

pub async fn clear_root_index(root_id: String, clear_transfers: bool) -> Result<u64> {
    let rt = get_runtime()?;
    let n = rt.repo.clear_root_entries(&root_id, clear_transfers)?;
    rt.transfers.broadcast_snapshot();
    Ok(n)
}

pub async fn remove_storage_root(root_id: String) -> Result<()> {
    let rt = get_runtime()?;
    rt.repo.remove_root(&root_id)?;
    rt.transfers.broadcast_snapshot();
    Ok(())
}

pub async fn reset_all_cached_account_data() -> Result<()> {
    let rt = get_runtime()?;
    rt.repo.reset_account_data()?;
    rt.transfers.broadcast_snapshot();
    Ok(())
}

pub async fn get_thumbnail_bytes(entry_id: String) -> Result<Option<Vec<u8>>> {
    let rt = get_runtime()?;
    rt.repo.load_decrypted_thumbnail(&entry_id)
}

pub async fn sync_remote_root_index(root_id: String, max_messages: u32) -> Result<u32> {
    let rt = get_runtime()?;
    rt.mtproto
        .index_remote_root(&root_id, max_messages.min(500) as usize)
        .await
}

pub async fn toggle_star(entry_id: String, starred: bool) -> Result<()> {
    let rt = get_runtime()?;
    rt.repo.set_entry_starred(&entry_id, starred)
}

pub async fn move_entries_to_bin(entry_ids: Vec<String>) -> Result<()> {
    let rt = get_runtime()?;
    rt.repo.trash_entries(&entry_ids)
}

pub async fn restore_entries_from_bin(entry_ids: Vec<String>) -> Result<()> {
    let rt = get_runtime()?;
    rt.repo.restore_entries(&entry_ids)
}

pub async fn empty_bin(also_delete_telegram: bool) -> Result<()> {
    let rt = get_runtime()?;
    let ids = rt.repo.empty_bin_ids()?;
    if ids.is_empty() {
        return Ok(());
    }
    delete_entries_permanently(ids, also_delete_telegram).await
}

pub async fn list_starred_entries() -> Result<Vec<DriveEntryDto>> {
    let rt = get_runtime()?;
    let rows = rt.repo.list_starred()?;
    let unlocked = rt.mtproto.unlocked_vault_deks.read().unwrap();
    Ok(rows.into_iter().map(|e| map_entry(e, &unlocked)).collect())
}

pub async fn list_recent_entries(limit: u32) -> Result<Vec<DriveEntryDto>> {
    let rt = get_runtime()?;
    let rows = rt.repo.list_recent(limit.min(500))?;
    let unlocked = rt.mtproto.unlocked_vault_deks.read().unwrap();
    Ok(rows.into_iter().map(|e| map_entry(e, &unlocked)).collect())
}

pub async fn list_bin_entries() -> Result<Vec<DriveEntryDto>> {
    let rt = get_runtime()?;
    let rows = rt.repo.list_bin()?;
    let unlocked = rt.mtproto.unlocked_vault_deks.read().unwrap();
    Ok(rows.into_iter().map(|e| map_entry(e, &unlocked)).collect())
}

pub async fn make_entry_copy(entry_id: String) -> Result<DriveEntryDto> {
    let rt = get_runtime()?;
    let rec = rt.repo.make_entry_copy(&entry_id)?;
    let unlocked = rt.mtproto.unlocked_vault_deks.read().unwrap();
    Ok(map_entry(rec, &unlocked))
}

pub async fn list_root_folders(root_id: String) -> Result<Vec<DriveEntryDto>> {
    let rt = get_runtime()?;
    let rows = rt.repo.list_all_folders(&root_id)?;
    let unlocked = rt.mtproto.unlocked_vault_deks.read().unwrap();
    Ok(rows.into_iter().map(|e| map_entry(e, &unlocked)).collect())
}

pub async fn extract_document_preview(entry_id: String) -> Result<DocumentPreviewDto> {
    let rt = get_runtime()?;
    let entry = rt
        .repo
        .get_entry(&entry_id)?
        .ok_or_else(|| anyhow!("entry not found: {entry_id}"))?;
    if entry.is_dir {
        return Err(anyhow!("cannot preview a folder as document"));
    }
    if entry.size_bytes == 0 {
        return parse_document_preview(&entry.name, &[]);
    }
    if entry.size_bytes > 50 * 1024 * 1024 {
        return Err(anyhow!(
            "File exceeds 50 MB in-app document preview limit; please download it instead."
        ));
    }
    let bytes = rt
        .mtproto
        .read_entry_range(&entry_id, 0, entry.size_bytes - 1)
        .await?;
    parse_document_preview(&entry.name, &bytes)
}
