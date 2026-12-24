use crate::api::types::{DocumentPreviewDto, SheetPreviewDto, SlidePreviewDto};
use anyhow::{anyhow, Result};
use quick_xml::events::Event;
use quick_xml::Reader;
use std::collections::HashMap;
use std::io::{Cursor, Read};
use zip::ZipArchive;

pub fn parse_document_preview(file_name: &str, bytes: &[u8]) -> Result<DocumentPreviewDto> {
    let lower = file_name.to_lowercase();
    if lower.ends_with(".pptx") {
        return parse_pptx(bytes);
    }
    if lower.ends_with(".xlsx") {
        return parse_xlsx(bytes);
    }
    if lower.ends_with(".docx") {
        return parse_docx(bytes);
    }
    if lower.ends_with(".csv") || lower.ends_with(".tsv") {
        let delim = if lower.ends_with(".tsv") { '\t' } else { ',' };
        return Ok(parse_delimited_text(file_name, bytes, delim));
    }

    let capped = &bytes[..bytes.len().min(512 * 1024)];
    let text = String::from_utf8_lossy(capped).to_string();
    Ok(DocumentPreviewDto {
        kind: "text".into(),
        text_content: Some(text),
        slides: Vec::new(),
        sheets: Vec::new(),
    })
}

fn parse_pptx(bytes: &[u8]) -> Result<DocumentPreviewDto> {
    let mut archive =
        ZipArchive::new(Cursor::new(bytes)).map_err(|e| anyhow!("invalid PPTX archive: {e}"))?;

    let mut slide_entries: Vec<(u32, String)> = Vec::new();
    for i in 0..archive.len() {
        let f = archive.by_index(i)?;
        let name = f.name().to_string();
        if let Some(rest) = name.strip_prefix("ppt/slides/slide") {
            if let Some(num_s) = rest.strip_suffix(".xml") {
                if let Ok(num) = num_s.parse::<u32>() {
                    slide_entries.push((num, name));
                }
            }
        }
    }
    slide_entries.sort_by_key(|(n, _)| *n);

    let mut slides = Vec::with_capacity(slide_entries.len());
    for (num, path) in slide_entries {
        let mut xml = String::new();
        archive.by_name(&path)?.read_to_string(&mut xml)?;
        let paragraphs = extract_xml_paragraphs(&xml, b"a:p", b"a:t");

        let note_path = format!("ppt/notesSlides/notesSlide{num}.xml");
        let notes = if let Ok(mut nf) = archive.by_name(&note_path) {
            let mut nxml = String::new();
            let _ = nf.read_to_string(&mut nxml);
            let np = extract_xml_paragraphs(&nxml, b"a:p", b"a:t");
            let joined = np.join("\n").trim().to_string();
            if joined.is_empty() { None } else { Some(joined) }
        } else {
            None
        };

        let title = paragraphs
            .first()
            .cloned()
            .unwrap_or_else(|| format!("Slide {num}"));
        let bullets = if paragraphs.len() > 1 {
            paragraphs[1..].to_vec()
        } else {
            Vec::new()
        };

        slides.push(SlidePreviewDto {
            slide_number: num,
            title,
            bullets,
            notes,
        });
    }

    Ok(DocumentPreviewDto {
        kind: "pptx".into(),
        text_content: None,
        slides,
        sheets: Vec::new(),
    })
}

fn parse_docx(bytes: &[u8]) -> Result<DocumentPreviewDto> {
    let mut archive =
        ZipArchive::new(Cursor::new(bytes)).map_err(|e| anyhow!("invalid DOCX archive: {e}"))?;
    let mut xml = String::new();
    archive
        .by_name("word/document.xml")
        .map_err(|_| anyhow!("missing word/document.xml"))?
        .read_to_string(&mut xml)?;
    let paragraphs = extract_xml_paragraphs(&xml, b"w:p", b"w:t");
    Ok(DocumentPreviewDto {
        kind: "docx".into(),
        text_content: Some(paragraphs.join("\n\n")),
        slides: Vec::new(),
        sheets: Vec::new(),
    })
}

fn extract_xml_paragraphs(xml: &str, para_tag: &[u8], text_tag: &[u8]) -> Vec<String> {
    let mut reader = Reader::from_str(xml);
    let mut out = Vec::new();
    let mut current_para = String::new();
    let mut in_text = false;

    loop {
        match reader.read_event() {
            Ok(Event::Start(e)) => {
                if e.name().as_ref() == para_tag {
                    current_para.clear();
                } else if e.name().as_ref() == text_tag {
                    in_text = true;
                }
            }
            Ok(Event::End(e)) => {
                if e.name().as_ref() == text_tag {
                    in_text = false;
                } else if e.name().as_ref() == para_tag {
                    let trimmed = current_para.trim();
                    if !trimmed.is_empty() {
                        out.push(trimmed.to_string());
                    }
                    current_para.clear();
                }
            }
            Ok(Event::Text(t)) if in_text => {
                if let Ok(decoded) = t.unescape() {
                    current_para.push_str(&decoded);
                }
            }
            Ok(Event::Eof) => break,
            Err(_) => break,
            _ => {}
        }
    }
    out
}

fn parse_xlsx(bytes: &[u8]) -> Result<DocumentPreviewDto> {
    let mut archive =
        ZipArchive::new(Cursor::new(bytes)).map_err(|e| anyhow!("invalid XLSX archive: {e}"))?;

    let shared_strings = if let Ok(mut sf) = archive.by_name("xl/sharedStrings.xml") {
        let mut xml = String::new();
        sf.read_to_string(&mut xml)?;
        parse_shared_strings(&xml)
    } else {
        Vec::new()
    };

    let sheet_names = if let Ok(mut wf) = archive.by_name("xl/workbook.xml") {
        let mut xml = String::new();
        wf.read_to_string(&mut xml)?;
        parse_workbook_sheet_names(&xml)
    } else {
        Vec::new()
    };

    let mut sheet_paths: Vec<(u32, String)> = Vec::new();
    for i in 0..archive.len() {
        let f = archive.by_index(i)?;
        let name = f.name().to_string();
        if let Some(rest) = name.strip_prefix("xl/worksheets/sheet") {
            if let Some(num_s) = rest.strip_suffix(".xml") {
                if let Ok(num) = num_s.parse::<u32>() {
                    sheet_paths.push((num, name));
                }
            }
        }
    }
    sheet_paths.sort_by_key(|(n, _)| *n);

    let mut sheets = Vec::with_capacity(sheet_paths.len());
    for (idx, (num, path)) in sheet_paths.into_iter().enumerate() {
        let mut xml = String::new();
        archive.by_name(&path)?.read_to_string(&mut xml)?;
        let rows = parse_worksheet_rows(&xml, &shared_strings, 400, 40);
        let title = sheet_names
            .get(idx)
            .cloned()
            .unwrap_or_else(|| format!("Sheet{num}"));
        sheets.push(SheetPreviewDto { name: title, rows });
    }

    Ok(DocumentPreviewDto {
        kind: "xlsx".into(),
        text_content: None,
        slides: Vec::new(),
        sheets,
    })
}

fn parse_shared_strings(xml: &str) -> Vec<String> {
    let mut reader = Reader::from_str(xml);
    let mut out = Vec::new();
    let mut cur = String::new();
    let mut in_si = false;
    let mut in_t = false;
    loop {
        match reader.read_event() {
            Ok(Event::Start(e)) => match e.name().as_ref() {
                b"si" => {
                    in_si = true;
                    cur.clear();
                }
                b"t" if in_si => in_t = true,
                _ => {}
            },
            Ok(Event::End(e)) => match e.name().as_ref() {
                b"t" => in_t = false,
                b"si" => {
                    in_si = false;
                    out.push(cur.clone());
                }
                _ => {}
            },
            Ok(Event::Text(t)) if in_si && in_t => {
                if let Ok(dec) = t.unescape() {
                    cur.push_str(&dec);
                }
            }
            Ok(Event::Eof) | Err(_) => break,
            _ => {}
        }
    }
    out
}

fn parse_workbook_sheet_names(xml: &str) -> Vec<String> {
    let mut reader = Reader::from_str(xml);
    let mut names = Vec::new();
    loop {
        match reader.read_event() {
            Ok(Event::Empty(e)) | Ok(Event::Start(e)) if e.name().as_ref() == b"sheet" => {
                for attr in e.attributes().flatten() {
                    if attr.key.as_ref() == b"name" {
                        if let Ok(v) = attr.unescape_value() {
                            names.push(v.to_string());
                        }
                    }
                }
            }
            Ok(Event::Eof) | Err(_) => break,
            _ => {}
        }
    }
    names
}

fn col_ref_to_index(cell_ref: &str) -> usize {
    let mut col = 0usize;
    for b in cell_ref.bytes() {
        if b.is_ascii_alphabetic() {
            col = col * 26 + ((b.to_ascii_uppercase() - b'A') as usize + 1);
        } else {
            break;
        }
    }
    col.saturating_sub(1)
}

fn parse_worksheet_rows(
    xml: &str,
    shared_strings: &[String],
    max_rows: usize,
    max_cols: usize,
) -> Vec<Vec<String>> {
    let mut reader = Reader::from_str(xml);
    let mut rows: Vec<Vec<String>> = Vec::new();
    let mut cur_row: HashMap<usize, String> = HashMap::new();
    let mut max_col_seen = 0usize;
    let mut cur_col_idx = 0usize;
    let mut cur_type = String::new();
    let mut cur_val = String::new();
    let mut in_row = false;
    let mut in_v = false;
    let mut in_is_t = false;

    loop {
        match reader.read_event() {
            Ok(Event::Start(e)) => match e.name().as_ref() {
                b"row" => {
                    if rows.len() >= max_rows {
                        break;
                    }
                    in_row = true;
                    cur_row.clear();
                    max_col_seen = 0;
                    cur_col_idx = 0;
                }
                b"c" if in_row => {
                    cur_type.clear();
                    cur_val.clear();
                    let mut ref_idx = None;
                    for attr in e.attributes().flatten() {
                        if attr.key.as_ref() == b"r" {
                            if let Ok(r) = attr.unescape_value() {
                                ref_idx = Some(col_ref_to_index(&r));
                            }
                        } else if attr.key.as_ref() == b"t" {
                            if let Ok(t) = attr.unescape_value() {
                                cur_type = t.to_string();
                            }
                        }
                    }
                    cur_col_idx = ref_idx.unwrap_or(cur_col_idx);
                }
                b"v" if in_row => in_v = true,
                b"t" if in_row => in_is_t = true,
                _ => {}
            },
            Ok(Event::Text(t)) if in_row && (in_v || in_is_t) => {
                if let Ok(dec) = t.unescape() {
                    cur_val.push_str(&dec);
                }
            }
            Ok(Event::End(e)) => match e.name().as_ref() {
                b"v" => in_v = false,
                b"t" => in_is_t = false,
                b"c" if in_row => {
                    let resolved = if cur_type == "s" {
                        cur_val
                            .trim()
                            .parse::<usize>()
                            .ok()
                            .and_then(|i| shared_strings.get(i).cloned())
                            .unwrap_or_default()
                    } else if cur_type == "b" {
                        if cur_val.trim() == "1" {
                            "TRUE".into()
                        } else {
                            "FALSE".into()
                        }
                    } else {
                        cur_val.clone()
                    };
                    if cur_col_idx < max_cols {
                        max_col_seen = max_col_seen.max(cur_col_idx);
                        cur_row.insert(cur_col_idx, resolved);
                    }
                    cur_col_idx += 1;
                }
                b"row" if in_row => {
                    in_row = false;
                    let width = (max_col_seen + 1).min(max_cols);
                    let mut line = vec![String::new(); width];
                    for (idx, val) in cur_row.drain() {
                        if idx < width {
                            line[idx] = val;
                        }
                    }
                    rows.push(line);
                }
                _ => {}
            },
            Ok(Event::Eof) | Err(_) => break,
            _ => {}
        }
    }

    let max_width = rows.iter().map(|r| r.len()).max().unwrap_or(0);
    for r in &mut rows {
        r.resize(max_width, String::new());
    }
    rows
}

fn parse_delimited_text(name: &str, bytes: &[u8], delim: char) -> DocumentPreviewDto {
    let text = String::from_utf8_lossy(&bytes[..bytes.len().min(512 * 1024)]);
    let mut rows = Vec::new();
    for line in text.lines().take(400) {
        rows.push(split_csv_line(line, delim));
    }
    let width = rows.iter().map(|r| r.len()).max().unwrap_or(0).min(40);
    for r in &mut rows {
        r.truncate(width);
        r.resize(width, String::new());
    }
    DocumentPreviewDto {
        kind: "xlsx".into(),
        text_content: None,
        slides: Vec::new(),
        sheets: vec![SheetPreviewDto {
            name: name.to_string(),
            rows,
        }],
    }
}

fn split_csv_line(line: &str, delim: char) -> Vec<String> {
    let mut cols = Vec::new();
    let mut cur = String::new();
    let mut in_quotes = false;
    let mut chars = line.chars().peekable();
    while let Some(c) = chars.next() {
        if c == '"' {
            if in_quotes && chars.peek() == Some(&'"') {
                cur.push('"');
                let _ = chars.next();
            } else {
                in_quotes = !in_quotes;
            }
        } else if c == delim && !in_quotes {
            cols.push(cur.clone());
            cur.clear();
        } else {
            cur.push(c);
        }
    }
    cols.push(cur);
    cols
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;
    use zip::write::SimpleFileOptions;

    #[test]
    fn extracts_pptx_slides_and_xlsx_sheets() {
        // Minimal PPTX in memory
        let mut pptx_buf = Vec::new();
        {
            let mut zw = zip::ZipWriter::new(Cursor::new(&mut pptx_buf));
            let opts = SimpleFileOptions::default();
            zw.start_file("ppt/slides/slide1.xml", opts).unwrap();
            zw.write_all(br#"<p:sld xmlns:p="x" xmlns:a="a"><p:cSld><p:spTree><p:sp><p:txBody><a:p><a:r><a:t>Quarter Review</a:t></a:r></a:p><a:p><a:r><a:t>Revenue grew 25%</a:t></a:r></a:p></p:txBody></p:sp></p:spTree></p:cSld></p:sld>"#).unwrap();
            zw.finish().unwrap();
        }
        let doc = parse_document_preview("deck.pptx", &pptx_buf).unwrap();
        assert_eq!(doc.kind, "pptx");
        assert_eq!(doc.slides.len(), 1);
        assert_eq!(doc.slides[0].title, "Quarter Review");
        assert_eq!(doc.slides[0].bullets, vec!["Revenue grew 25%"]);

        // Minimal XLSX in memory
        let mut xlsx_buf = Vec::new();
        {
            let mut zw = zip::ZipWriter::new(Cursor::new(&mut xlsx_buf));
            let opts = SimpleFileOptions::default();
            zw.start_file("xl/workbook.xml", opts).unwrap();
            zw.write_all(br#"<workbook><sheets><sheet name="Summary" sheetId="1"/></sheets></workbook>"#).unwrap();
            zw.start_file("xl/sharedStrings.xml", opts).unwrap();
            zw.write_all(br#"<sst><si><t>Metric</t></si><si><t>Value</t></si></sst>"#).unwrap();
            zw.start_file("xl/worksheets/sheet1.xml", opts).unwrap();
            zw.write_all(br#"<worksheet><sheetData><row r="1"><c r="A1" t="s"><v>0</v></c><c r="B1" t="s"><v>1</v></c></row><row r="2"><c r="A2" t="inlineStr"><is><t>Users</t></is></c><c r="B2"><v>42</v></c></row></sheetData></worksheet>"#).unwrap();
            zw.finish().unwrap();
        }
        let xdoc = parse_document_preview("metrics.xlsx", &xlsx_buf).unwrap();
        assert_eq!(xdoc.kind, "xlsx");
        assert_eq!(xdoc.sheets.len(), 1);
        assert_eq!(xdoc.sheets[0].name, "Summary");
        assert_eq!(xdoc.sheets[0].rows[0], vec!["Metric", "Value"]);
        assert_eq!(xdoc.sheets[0].rows[1], vec!["Users", "42"]);
    }
}
