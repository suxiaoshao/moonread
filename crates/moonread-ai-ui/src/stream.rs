use super::*;

// Only complete tags participate in a preview. Never copy unfinished attributes or JS.
pub(super) fn preview(src: &str) -> R<String> {
    if src.len() > 12288 {
        return Err("输入过长");
    }
    let start = src.len() - src.trim_start().len();
    let body = src.get(start..).ok_or("等待布局")?;
    let mut open: Vec<&str> = vec![];
    let mut end = 0;
    let mut at = 0;
    let mut leaves = 0;
    let data = body.as_bytes();
    while at < data.len() {
        if data[at].is_ascii_whitespace() {
            at += 1;
            continue;
        }
        // A chunk may contain both a complete control and the start of a
        // dynamic list. Keep the checked control and leave the whole expression
        // for the final, full parser. No expression is completed heuristically.
        if leaves > 0 && data[at] == b'{' {
            break;
        }
        if !open.is_empty() && data[at] != b'<' {
            return Err("只支持标签内容");
        }
        if data[at] != b'<' {
            break;
        }
        let pos = at;
        at += 1;
        let mut quoted = 0u8;
        let mut depth = 0usize;
        let mut closed = false;
        while at < data.len() {
            let ch = data[at];
            at += 1;
            if quoted != 0 {
                if ch == b'\\' {
                    at += 1
                } else if ch == quoted {
                    quoted = 0
                }
                continue;
            }
            match ch {
                b'"' | b'\'' => quoted = ch,
                b'{' => depth += 1,
                b'}' => depth = depth.checked_sub(1).ok_or("多余的括号")?,
                b'>' if depth == 0 => {
                    closed = true;
                    break;
                }
                _ => {}
            }
        }
        if !closed {
            break;
        }
        let tag = body[pos + 1..at - 1].trim();
        if let Some(name) = tag.strip_prefix('/') {
            if open.pop() != Some(name.trim()) {
                return Err("结束标签不匹配");
            }
        } else if tag.ends_with('/') {
            leaves += 1;
        } else {
            let name = tag.split_ascii_whitespace().next().ok_or("空标签")?;
            if !matches!(
                name,
                "VStack" | "Section" | "Row" | "Card" | "Grid" | "Flow" | "Stack" | "Drawing"
            ) || open.len() >= 10
            {
                return Err("无效容器");
            }
            open.push(name);
        }
        if leaves > 0 {
            end = at
        }
        if open.is_empty() {
            break;
        }
    }
    if end == 0 {
        return Err("等待首个组件");
    }
    let mut out = src[..start + end].to_owned();
    for name in open.into_iter().rev() {
        out.push_str(&format!("</{name}>"))
    }
    Ok(out)
}
