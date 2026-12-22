//! Validate the complete geometric contract separately from the JSX grammar.
//! A prefix may omit later targets. Only selectors already resolvable can emit an event.
use super::*;

fn key(v: &Value) -> R<&str> {
    let s = required(v, 48)?;
    if !s
        .chars()
        .all(|c| c.is_ascii_alphanumeric() || matches!(c, '_' | '-' | '.'))
    {
        return Err("绘图键无效");
    }
    Ok(s)
}
fn pair(v: &Value) -> R<[f64; 2]> {
    let a = v
        .as_array()
        .filter(|a| a.len() == 2)
        .ok_or("需要两个坐标")?;
    Ok([bounded(&a[0])?, bounded(&a[1])?])
}

struct Canvas([f64; 2]);
impl Canvas {
    fn point(&self, v: &Value) -> R<()> {
        self.check(pair(v)?)
    }
    fn check(&self, [x, y]: [f64; 2]) -> R<()> {
        if !(0.0..=self.0[0]).contains(&x) || !(0.0..=self.0[1]).contains(&y) {
            return Err("坐标超出画面");
        }
        Ok(())
    }
    fn path(&self, v: &Value) -> R<usize> {
        let parts = v
            .as_array()
            .filter(|p| (2..=48).contains(&p.len()))
            .ok_or("路径过长或过短")?;
        let mut open = false;
        let mut strokes = 0;
        for part in parts {
            let args = part
                .as_array()
                .filter(|a| !a.is_empty())
                .ok_or("无效路径")?;
            let count = match args[0].as_str() {
                Some("M") => {
                    open = true;
                    strokes = 0;
                    2
                }
                Some("L") if open => {
                    strokes += 1;
                    2
                }
                Some("Q") if open => {
                    strokes += 1;
                    4
                }
                Some("C") if open => {
                    strokes += 1;
                    6
                }
                Some("Z") if open && strokes >= 2 => {
                    open = false;
                    0
                }
                _ => return Err("无效路径命令"),
            };
            if args.len() != count + 1 {
                return Err("路径参数无效");
            }
            for xy in args[1..].as_chunks::<2>().0 {
                self.check([bounded(&xy[0])?, bounded(&xy[1])?])?
            }
        }
        if strokes == 0 {
            return Err("缺少路径段");
        }
        Ok(parts.len())
    }
}

pub(super) fn validate(view: &Value, partial: bool) -> R<(HashSet<String>, usize)> {
    let props = &view["props"];
    let [w, h] = pair(&props["size"])?;
    if !(1.0..=4096.).contains(&w) || !(1.0..=4096.).contains(&h) || !(0.25..=2.).contains(&(h / w))
    {
        return Err("画面比例无效");
    }
    let canvas = Canvas([w, h]);
    let marks = view["children"]
        .as_array()
        .filter(|marks| (1..=64).contains(&marks.len()))
        .ok_or("绘图数量无效")?;
    let mut keys = HashSet::new();
    let mut points = HashSet::new();
    let mut links = Vec::new();
    let mut aliases = Vec::new();
    let mut segments = 0;
    let mut bytes = 0;
    for mark in marks {
        let tag = required(&mark["tag"], 12)?;
        if !mark["children"].as_array().is_some_and(Vec::is_empty) {
            return Err("图元不能嵌套");
        }
        let p = &mark["props"];
        for (k, v) in p.as_object().ok_or("图元属性无效")? {
            if !attribute(tag, k) {
                return Err("图元属性未开放");
            }
            match k.as_str() {
                "key" | "from" | "to" | "pick" => {
                    key(v)?;
                }
                "text" | "name" | "detail" | "ref" => {
                    bytes += required(
                        v,
                        match k.as_str() {
                            "detail" => 900,
                            "ref" => 160,
                            _ => 96,
                        },
                    )?
                    .len();
                }
                "at" | "via" => canvas.point(v)?,
                "arrow" | "dash" if v.is_boolean() => (),
                "radius" if (2.0..=28.).contains(&bounded(v)?) => (),
                "tone" | "fill"
                    if matches!(
                        v.as_str(),
                        Some("line" | "ink" | "accent" | "muted" | "soft" | "paper" | "none")
                    ) => {}
                "d" => segments += canvas.path(v)?,
                _ => return Err("图元属性无效"),
            }
        }
        if bytes > 6000 || segments > 160 {
            return Err("图元内容超出预算");
        }
        if let Some(k) = p.get("key") {
            let k = key(k)?;
            if !keys.insert(k.to_owned()) || p.get("pick").is_some() {
                return Err("图元键重复");
            }
            required(p.get("name").unwrap_or(&p["text"]), 96)?;
        } else {
            if p.get("ref").is_some() || p.get("detail").is_some() {
                return Err("证据需要唯一对象");
            }
            if let Some(k) = p.get("pick") {
                aliases.push(key(k)?)
            }
        }
        match tag {
            "Point" => {
                canvas.point(&p["at"])?;
                points.insert(key(&p["key"])?);
            }
            "Link" => {
                let (a, b) = (key(&p["from"])?, key(&p["to"])?);
                if a == b {
                    return Err("同一端点");
                }
                links.push((key(&p["key"])?, a, b));
            }
            "Path" if p.get("d").is_some() => (),
            "Label" => {
                canvas.point(&p["at"])?;
                required(&p["text"], 96)?;
            }
            _ => return Err("绘图中仅允许图元"),
        }
    }
    for (id, a, b) in links {
        if !points.contains(a) || !points.contains(b) {
            if !partial {
                return Err("缺少连接端点");
            }
            keys.remove(id);
        }
    }
    if let Some(initial) = props.get("initial") {
        aliases.push(key(initial)?)
    }
    if !partial && (keys.is_empty() || aliases.iter().any(|k| !keys.contains(*k))) {
        return Err("选中对象不存在");
    }
    Ok((keys, marks.len()))
}
