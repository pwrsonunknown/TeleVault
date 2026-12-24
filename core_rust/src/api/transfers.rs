use crate::runtime::get_runtime;
use crate::api::types::{TransferJobDto, TransferSnapshotDto, UploadRequestDto};
use crate::db::repo::TransferJobRecord;
use crate::frb_generated::StreamSink;
use anyhow::Result;

fn map_job(j: TransferJobRecord) -> TransferJobDto {
    TransferJobDto {
        id: j.id,
        kind: j.kind,
        name: j.name,
        bytes_done: j.bytes_done,
        bytes_total: j.bytes_total,
        part_index: j.part_index,
        part_total: j.part_total,
        state: j.state,
        error_message: j.error_message,
        next_retry_unix: j.next_retry_unix,
    }
}

pub async fn enqueue_uploads(items: Vec<UploadRequestDto>) -> Result<Vec<String>> {
    let rt = get_runtime()?;
    let mut ids = Vec::with_capacity(items.len());
    for item in items {
        let id = rt.transfers.enqueue_upload(
            item.local_path,
            item.root_id,
            item.parent_id,
            item.zip_if_folder,
            item.chunk_over_2gb,
            item.vault_id,
        )?;
        ids.push(id);
    }
    Ok(ids)
}

pub async fn enqueue_remote_url_upload(
    url: String,
    root_id: String,
    parent_id: Option<String>,
    max_bytes: u64,
    vault_id: Option<String>,
) -> Result<String> {
    let rt = get_runtime()?;
    rt.transfers
        .enqueue_remote_url_upload(url, root_id, parent_id, max_bytes, vault_id)
}

pub async fn enqueue_downloads(entry_ids: Vec<String>, dest_dir: String) -> Result<Vec<String>> {
    let rt = get_runtime()?;
    let mut ids = Vec::with_capacity(entry_ids.len());
    for eid in entry_ids {
        ids.push(rt.transfers.enqueue_download(eid, dest_dir.clone())?);
    }
    Ok(ids)
}

pub async fn cancel_transfer(job_id: String) -> Result<()> {
    let rt = get_runtime()?;
    rt.transfers.cancel_job(&job_id)
}

pub async fn pause_transfer(job_id: String) -> Result<()> {
    let rt = get_runtime()?;
    rt.transfers.pause_job(&job_id)
}

pub async fn resume_transfer(job_id: String) -> Result<()> {
    let rt = get_runtime()?;
    rt.transfers.resume_job(&job_id)
}

pub async fn set_transfer_concurrency(max_uploads: u8, max_downloads: u8) -> Result<()> {
    let rt = get_runtime()?;
    rt.transfers
        .set_concurrency(max_uploads, max_downloads)
        .await;
    Ok(())
}

pub async fn list_transfers() -> Result<Vec<TransferJobDto>> {
    let rt = get_runtime()?;
    Ok(rt
        .repo
        .list_transfer_jobs()?
        .into_iter()
        .map(map_job)
        .collect())
}

pub async fn subscribe_transfers(sink: StreamSink<TransferSnapshotDto>) -> Result<()> {
    let rt = get_runtime()?;
    let mut rx = rt.transfers.subscribe();
    let initial = rt
        .repo
        .list_transfer_jobs()?
        .into_iter()
        .map(map_job)
        .collect();
    let _ = sink.add(TransferSnapshotDto {
        active_uploads: 0,
        active_downloads: 0,
        jobs: initial,
    });

    while let Ok(evt) = rx.recv().await {
        let dto = TransferSnapshotDto {
            active_uploads: evt.active_uploads,
            active_downloads: evt.active_downloads,
            jobs: evt.jobs.into_iter().map(map_job).collect(),
        };
        if sink.add(dto).is_err() {
            break;
        }
    }
    Ok(())
}
