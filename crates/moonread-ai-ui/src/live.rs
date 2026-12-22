//! C v1. Only checked update/JSX trees reach a fresh VM. State and view are committed together.
use super::*;
use crate::compiler::{Compiler, parse};
use std::{
    collections::HashSet,
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    },
};

mod drawing;

type Ticket = Arc<AtomicBool>;
const GUARDS: &str = include_str!("guard.js");

pub fn is_component(tag: &str) -> bool {
    matches!(
        tag,
        "Drawing"
            | "Point"
            | "Link"
            | "Path"
            | "Label"
            | "Grid"
            | "Flow"
            | "Stack"
            | "Badge"
            | "Icon"
            | "Divider"
            | "Graph"
            | "Flashcard"
            | "VStack"
            | "Row"
            | "Section"
            | "Card"
            | "Headline"
            | "Text"
            | "Caption"
            | "Bar"
            | "Metric"
            | "Slider"
            | "Choice"
            | "Toggle"
            | "Reveal"
            | "Action"
            | "Chart"
            | "Table"
            | "Timeline"
            | "Entry"
            | "Source"
            | "Book"
            | "Chapter"
    )
}
pub fn attribute(tag: &str, prop: &str) -> bool {
    if prop == "key" {
        return true;
    }
    let names = match tag {
        "Drawing" => "id label size initial",
        "Point" => "at text name detail ref radius",
        "Link" => "from to via at text name detail ref arrow",
        "Path" => "d tone fill dash arrow name detail ref pick",
        "Label" => "at text tone name detail ref pick",
        "Section" => "title",
        "Card" => "id title selected",
        "Badge" => "text",
        "Icon" => "name label",
        "Stack" => "align",
        "Graph" => "id label nodes edges initial",
        "Flashcard" => "id label front back initial",
        "Headline" | "Text" | "Caption" => "text",
        "Metric" => "label value unit",
        "Bar" => "label value max unit",
        "Action" => "id label",
        "Entry" => "id label text",
        "Toggle" => "id label initial",
        "Reveal" => "id label initial text",
        "Slider" => "id label min max initial unit",
        "Choice" => "id label initial options",
        "Chart" => "id label kind columns rows initial unit total",
        "Table" => "id label columns rows initial",
        "Timeline" => "id label rows initial refs",
        "Book" | "Chapter" | "Source" => "ref",
        _ => "",
    };
    names.split_ascii_whitespace().any(|k| k == prop)
}
fn bounded(n: &Value) -> R<f64> {
    n.as_f64()
        .filter(|v| v.is_finite() && v.abs() <= 1e9)
        .ok_or("数字超出范围")
}
fn plain(n: &Value, cap: usize) -> R<&str> {
    n.as_str()
        .filter(|s| s.len() <= cap && !s.chars().any(|c| c.is_control() && c != '\n'))
        .ok_or("文本格式无效")
}
fn required(n: &Value, cap: usize) -> R<&str> {
    let s = plain(n, cap)?;
    if s.trim().is_empty() {
        Err("缺少可读标签")
    } else {
        Ok(s)
    }
}
fn index(n: &Value) -> R<usize> {
    let x = bounded(n)?;
    if x < 0. || x.fract() != 0. {
        Err("索引须为非负整数")
    } else {
        Ok(x as usize)
    }
}
fn state_ok(v: &Value, d: usize) -> R<()> {
    if d > 10 {
        return Err("状态太深");
    }
    if let Some(obj) = v.as_object() {
        if obj.len() > 128 {
            return Err("字段过多");
        }
        for (k, child) in obj {
            if k.len() > 48
                || k.starts_with("__")
                || matches!(
                    k.as_str(),
                    "constructor" | "prototype" | "toJSON" | "toString" | "valueOf"
                )
            {
                return Err("不允许的字段");
            }
            state_ok(child, d + 1)?;
        }
    } else if let Some(a) = v.as_array() {
        if a.len() > 128 {
            return Err("状态数组过长");
        }
        for child in a {
            state_ok(child, d + 1)?;
        }
    } else if v.is_number() {
        bounded(v)?;
    } else if v.is_string() {
        plain(v, 2048)?;
    }
    Ok(())
}

// A quoted JSON number from a small model is unambiguous only in a numeric slot.
// Never coerce identifiers, table cells, empty text, nulls or the underlying JS state.
fn numeric_slot(v: &mut Value) {
    if let Some(text) = v.as_str()
        && text.len() <= 32
        && text.trim() == text
        && let Ok(Value::Number(n)) = serde_json::from_str::<Value>(text)
    {
        *v = Value::Number(n);
    }
}
fn normalize_view(view: &mut Value, depth: usize) -> R<()> {
    if depth > 10 {
        return Err("界面过深");
    }
    let scatter = view["props"]["kind"] == "scatter";
    match view["tag"].as_str() {
        Some("Chart") => {
            if let Some(rows) = view["props"].get_mut("rows").and_then(Value::as_array_mut) {
                for row in rows {
                    if let Some(cells) = row.as_array_mut() {
                        for cell in cells.iter_mut().skip(if scatter { 0 } else { 1 }) {
                            numeric_slot(cell);
                        }
                    }
                }
            }
        }
        Some("Metric" | "Bar") => {
            if let Some(value) = view["props"].get_mut("value") {
                numeric_slot(value);
            }
        }
        _ => {}
    }
    if let Some(children) = view.get_mut("children").and_then(Value::as_array_mut) {
        for child in children {
            normalize_view(child, depth + 1)?;
        }
    }
    Ok(())
}
fn validate_data(tag: &str, p: &Value) -> R<()> {
    let rows = p["rows"].as_array().ok_or("缺少数据行")?;
    if rows.len() > 32 {
        return Err("最多支持 32 行");
    }
    if !rows.is_empty() && index(&p["initial"])? >= rows.len() {
        return Err("所选行不存在");
    }
    if rows.is_empty() && !p["initial"].is_null() && index(&p["initial"])? != 0 {
        return Err("空数据不能指定一行");
    }
    let chart = tag == "Chart";
    let timeline = tag == "Timeline";
    if timeline && let Some(refs) = p.get("refs") {
        let refs = refs
            .as_array()
            .filter(|v| v.len() == rows.len())
            .ok_or("来源与事件不匹配")?;
        for value in refs {
            if !value.is_null() {
                required(value, 160)?;
            }
        }
    }
    let kind = if chart { required(&p["kind"], 16)? } else { "" };
    if chart
        && !matches!(
            kind,
            "bar" | "horizontal" | "line" | "area" | "scatter" | "pie" | "donut"
        )
    {
        return Err("暂不支持此图表");
    }
    let width = if timeline {
        2
    } else {
        let names = p["columns"].as_array().ok_or("缺少列名")?;
        let mut seen = HashSet::new();
        if !(2..=if chart { 4 } else { 6 }).contains(&names.len()) {
            return Err("需要标签列和数据列");
        }
        for name in names {
            if !seen.insert(required(name, 60)?) {
                return Err("列名必须唯一");
            }
        }
        names.len()
    };
    if matches!(kind, "pie" | "donut") {
        if width != 2 {
            return Err("占比图只接受一个数值系列");
        }
        if !p["total"].is_null() {
            bounded(&p["total"])?;
        }
    }
    let mut keys = HashSet::new();
    for row in rows {
        let row = row
            .as_array()
            .filter(|r| r.len() == width)
            .ok_or("每行必须与列数一致")?;
        if kind == "scatter" || (row[0].is_number() && !timeline) {
            bounded(&row[0])?;
        } else {
            required(&row[0], 120)?;
        }
        let id = match row[0].as_f64() {
            Some(0.) => "0".to_string(),
            Some(v) => v.to_string(),
            None => required(&row[0], 120)?.to_string(),
        };
        if !keys.insert(id) {
            return Err("首列必须唯一");
        }
        for value in &row[1..] {
            if timeline {
                required(value, 1000)?;
            } else if value.is_null() {
                continue;
            } else if value.is_number() {
                bounded(value)?;
            } else if chart {
                return Err("图表需要数字或 null");
            } else {
                plain(value, 200)?;
            }
        }
    }
    Ok(())
}

fn contains_action(node: &Value) -> bool {
    node["props"].get("id").is_some()
        || matches!(node["tag"].as_str(), Some("Book" | "Chapter" | "Source"))
        || node["children"]
            .as_array()
            .is_some_and(|children| children.iter().any(contains_action))
}

// Node rows are [key, name, optional sourceRef]. Links address existing keys,
// never screen coordinates. The host draws and hit-tests the selected item.
fn validate_graph(p: &Value) -> R<usize> {
    let nodes = p["nodes"].as_array().ok_or("缺少关系节点")?;
    let edges = p["edges"].as_array().ok_or("缺少关系连线")?;
    if !(1..=8).contains(&nodes.len()) || edges.len() > 12 {
        return Err("关系图超出范围");
    }
    let mut keys = HashSet::new();
    for n in nodes {
        let row = n
            .as_array()
            .filter(|a| (2..=3).contains(&a.len()))
            .ok_or("节点应含标识和名称")?;
        if !keys.insert(required(&row[0], 48)?) {
            return Err("节点重复");
        }
        required(&row[1], 80)?;
        if let Some(v) = row.get(2)
            && !v.is_null()
        {
            required(v, 160)?;
        }
    }
    for e in edges {
        let row = e
            .as_array()
            .filter(|a| (3..=4).contains(&a.len()))
            .ok_or("关系应含两端和标签")?;
        let (a, b) = (required(&row[0], 48)?, required(&row[1], 48)?);
        if a == b || !keys.contains(a) || !keys.contains(b) {
            return Err("关系端点无效");
        }
        required(&row[2], 120)?;
        if let Some(v) = row.get(3)
            && !v.is_null()
        {
            required(v, 160)?;
        }
    }
    let count = nodes.len() + edges.len();
    if index(&p["initial"])? >= count {
        return Err("关系选择越界");
    }
    Ok(count)
}

#[derive(Default)]
struct Contract {
    count: usize,
    visualizations: usize,
    cells: usize,
    partial: bool,
    drawing_keys: HashMap<String, HashSet<String>>,
    controls: HashMap<String, (String, Value)>,
}
impl Contract {
    fn inspect(&mut self, view: &Value, d: usize, rows: usize) -> R<()> {
        self.count += 1;
        if d > 10 || self.count > 96 {
            return Err("界面过大");
        }
        let tag = required(&view["tag"], 32)?;
        // Nested adaptive rows multiply layout attempts. Bound native work
        // separately from VM fuel, including charts with many data cells.
        let rows = rows + usize::from(matches!(tag, "Row" | "Grid" | "Flow"));
        if rows > 2 {
            return Err("自适应布局嵌套过深");
        }
        let p = &view["props"];
        for (k, v) in p.as_object().ok_or("缺少属性")? {
            if !attribute(tag, k) {
                return Err("属性不在协议中");
            }
            match k.as_str() {
                "initial" | "min" | "max" | "value" | "columns" | "rows" | "total" | "refs"
                | "nodes" | "edges" | "selected" | "size" => (),
                "front" | "back" => {
                    required(v, 900)?;
                }
                "key" if v.is_number() => {
                    bounded(v)?;
                }
                "text" => {
                    plain(v, 1800)?;
                }
                "unit" => {
                    plain(v, 32)?;
                }
                _ => {
                    required(v, 160)?;
                }
            }
        }
        if matches!(
            tag,
            "Action"
                | "Entry"
                | "Slider"
                | "Choice"
                | "Reveal"
                | "Toggle"
                | "Table"
                | "Timeline"
                | "Chart"
                | "Graph"
                | "Drawing"
                | "Flashcard"
        ) || (tag == "Card" && p.get("id").is_some())
        {
            let id = required(&p["id"], 64)?;
            if id.chars().any(|c| c.is_control())
                || self
                    .controls
                    .insert(id.into(), (tag.into(), p.clone()))
                    .is_some()
            {
                return Err("控件编号必须唯一");
            }
            required(&p[if tag == "Card" { "title" } else { "label" }], 160)?;
        }
        match tag {
            "Icon" => {
                if !matches!(
                    p["name"].as_str(),
                    Some(
                        "person"
                            | "people"
                            | "book"
                            | "clock"
                            | "star"
                            | "check"
                            | "question"
                            | "link"
                            | "flag"
                            | "pin"
                            | "quote"
                    )
                ) {
                    return Err("未知的本地图标");
                }
            }
            "Badge" => {
                required(&p["text"], 96)?;
            }
            "Stack" => {
                if let Some(align) = p.get("align")
                    && !matches!(
                        align.as_str(),
                        Some(
                            "topLeading"
                                | "topTrailing"
                                | "center"
                                | "bottomLeading"
                                | "bottomTrailing"
                        )
                    )
                {
                    return Err("不支持的对齐方式");
                }
            }
            "Card" => {
                if let Some(selected) = p.get("selected")
                    && !selected.is_boolean()
                    && index(selected)? > 1
                {
                    return Err("卡片选中态无效");
                }
            }
            "Drawing" => {
                self.visualizations += 1;
                let (keys, count) = drawing::validate(view, self.partial)?;
                self.count += count;
                if self.visualizations > 4 || self.count > 96 || d >= 10 {
                    return Err("绘图超出预算");
                }
                self.drawing_keys
                    .insert(required(&p["id"], 64)?.into(), keys);
                return Ok(());
            }
            "Graph" => {
                self.visualizations += 1;
                if self.visualizations > 4 {
                    return Err("数据视图超出预算");
                }
                validate_graph(p)?;
            }
            "Flashcard" => {
                required(&p["front"], 900)?;
                required(&p["back"], 900)?;
                if index(&p["initial"])? > 1 {
                    return Err("卡片翻面值无效");
                }
            }
            "Metric" | "Bar" => {
                required(&p["label"], 160)?;
                if !p["value"].is_null() {
                    bounded(&p["value"])?;
                }
                if tag == "Bar" && !p["max"].is_null() {
                    bounded(&p["max"])?;
                }
            }
            "Chart" | "Table" | "Timeline" => {
                validate_data(tag, p)?;
                self.visualizations += 1;
                let width = p["columns"].as_array().map_or(2, Vec::len);
                self.cells += width * p["rows"].as_array().map_or(0, Vec::len);
                if self.visualizations > 4 || self.cells > 256 {
                    return Err("数据视图超出预算");
                }
            }
            "Book" | "Chapter" | "Source" => {
                required(&p["ref"], 160)?;
            }
            "Slider" => {
                let (lo, hi, x) = (index(&p["min"])?, index(&p["max"])?, index(&p["initial"])?);
                if hi <= lo || hi > 100000 || !(lo..=hi).contains(&x) {
                    return Err("滑杆范围无效");
                }
            }
            "Reveal" | "Toggle" => {
                if tag == "Reveal" {
                    required(&p["text"], 1800)?;
                }
                if !p["initial"].is_null()
                    && !p["initial"].is_boolean()
                    && index(&p["initial"])? > 1
                {
                    return Err("开关取值无效");
                }
            }
            "Choice" => {
                if !options(p)?.contains(&index(&p["initial"])?) {
                    return Err("初值不是选项");
                }
            }
            "Text" | "Headline" | "Caption" => {
                plain(&p["text"], 1800)?;
            }
            "VStack" | "Grid" | "Flow" | "Divider" | "Section" | "Row" | "Action" | "Entry" => (),
            _ => return Err("标签未开放"),
        }
        let children = view["children"].as_array().ok_or("缺少内容")?;
        if !children.is_empty()
            && !matches!(
                tag,
                "VStack" | "Card" | "Section" | "Row" | "Grid" | "Flow" | "Stack"
            )
        {
            return Err("叶标签不可嵌套");
        }
        if tag == "Stack" && children.len() > 4 {
            return Err("叠层过多");
        }
        for (i, c) in children.iter().enumerate() {
            if ((tag == "Card" && p.get("id").is_some()) || (tag == "Stack" && i > 0))
                && contains_action(c)
            {
                return Err("卡片和叠层不能遮挡操作");
            }
        }
        let mut keys = HashSet::new();
        for c in children {
            let k = &c["props"]["key"];
            if !k.is_null() && !keys.insert(k.to_string()) {
                return Err("同一列表不可重用键");
            }
            self.inspect(c, d + 1, rows)?;
        }
        Ok(())
    }
    fn event(&self, e: &Value) -> R<()> {
        let id = required(&e["id"], 64)?;
        let val = &e["value"];
        let (kind, p) = self.controls.get(id).ok_or("控件已不在当前界面")?;
        let valid = match kind.as_str() {
            "Action" | "Card" => val.is_null(),
            "Drawing" => self
                .drawing_keys
                .get(id)
                .is_some_and(|keys| val.as_str().is_some_and(|k| keys.contains(k))),
            "Graph" => index(val)? < validate_graph(p)?,
            "Flashcard" => matches!(val.as_str(), Some("flip" | "miss" | "known")),
            "Entry" => !required(val, 320)?.trim().is_empty(),
            "Slider" => (index(&p["min"])?..=index(&p["max"])?).contains(&index(val)?),
            "Chart" | "Table" | "Timeline" => {
                index(val)? < p["rows"].as_array().ok_or("图表无数据")?.len()
            }
            "Toggle" | "Reveal" => index(val)? <= 1,
            "Choice" => options(p)?.contains(&index(val)?),
            _ => false,
        };
        if valid {
            Ok(())
        } else {
            Err("事件值不合法")
        }
    }
}
fn options(p: &Value) -> R<Vec<usize>> {
    let mut list = vec![];
    for x in required(&p["options"], 64)?.split(',') {
        let val = x.trim().parse::<usize>().map_err(|_| "需要整数选项")?;
        if val > 100000 || list.contains(&val) || list.len() >= 6 {
            return Err("选项无效");
        }
        list.push(val);
    }
    Ok(list)
}

fn evaluate_live(src: &str, input: &str, partial: bool, stop: Ticket) -> R<String> {
    if src.len() > 12288 || input.len() > 24576 || src.contains('\0') {
        return Err("输入超出预算");
    }
    let started = Instant::now();
    let expired =
        move || stop.load(Ordering::Relaxed) || started.elapsed() > Duration::from_millis(80);
    if expired() {
        return Err("已取消");
    }
    let (i, _) = src
        .match_indices("<VStack>")
        .next()
        .ok_or("需要 VStack 视图")?;
    let (js, jsx) = src.split_at(i);
    let preview;
    let jsx = if partial {
        preview = stream::preview(jsx)?;
        &preview
    } else {
        jsx
    };
    let update = Compiler {
        src: js,
        view: false,
    }
    .update(parse(js, &expired)?.root_node())?;
    let view = Compiler {
        src: jsx,
        view: true,
    }
    .layout(parse(jsx, &expired)?.root_node())?;
    let data: Value = serde_json::from_str(input).map_err(|_| "状态损坏")?;
    let state = &data["state"];
    if !state.is_null() && !state.is_object() {
        return Err("不是本地状态");
    }
    state_ok(state, 0)?;
    let mut event = Value::Null;
    if !data["event"].is_null() {
        let e = &data["event"];
        if !e.is_object() || state.is_null() {
            return Err("事件无效");
        }
        event = json!({"id":e["id"],"value":e["value"]});
    }
    let rt = rquickjs::Runtime::new().map_err(|_| "无法创建脚本引擎")?;
    rt.set_memory_limit(4 << 20);
    rt.set_max_stack_size(256 * 1024);
    let budget = expired.clone();
    rt.set_interrupt_handler(Some(Box::new(budget)));
    let ctx = rquickjs::Context::full(&rt).map_err(|_| "无法创建局部环境")?;
    // Inspect the previous tree in a read-only pass before delivering an event.
    // Preview changes only rerender. They never reapply initialization or a gesture.
    let render = |event: &Value| -> R<(Value, Contract)> {
        if expired() {
            return Err("已停止计算");
        }
        let request = json!({"state":state,"event":event}).to_string();
        let source = format!(
            r#"(()=>{{
            {GUARDS}
            const input=JSON.parse({});
            function update(v_state,v_event){update}
            const state=input.state===null||input.event!==null?update(input.state,input.event||{{id:"",value:null}}):input.state;
            seal(state,10,12000);
            const view=(v_s=>({view}))(state);
            seal(view,34,24000);
            return JSON.stringify({{state,view}});
        }})()"#,
            json!(request)
        );
        let out = ctx
            .with(|ct| ct.eval::<String, _>(source))
            .map_err(|_| "局部计算无效或超出预算")?;
        if out.len() > 56000 || expired() {
            return Err("输出超出预算");
        }
        let mut result: Value = serde_json::from_str(&out).map_err(|_| "无法读取输出")?;
        if !result["state"].is_object() || result["state"].to_string().len() > 18000 {
            return Err("请返回短小的对象状态");
        }
        state_ok(&result["state"], 0)?;
        normalize_view(&mut result["view"], 0)?;
        let mut contract = Contract {
            partial,
            ..Contract::default()
        };
        contract.inspect(&result["view"], 0, 0)?;
        if contract.count < 2 {
            return Err("没有可呈现内容");
        }
        Ok((result, contract))
    };
    if !event.is_null() {
        render(&Value::Null)?.1.event(&event)?;
    }
    let result = render(&event)?.0;
    Ok(result.to_string())
}

#[unsafe(no_mangle)]
pub extern "C" fn moonread_ui_ticket() -> *const AtomicBool {
    Arc::into_raw(Arc::new(AtomicBool::new(false)))
}
#[unsafe(no_mangle)]
/// # Safety
/// Ticket must be retained until this call returns.
pub unsafe extern "C" fn moonread_ui_stop(p: *const AtomicBool) {
    unsafe { (*p).store(true, Ordering::Relaxed) }
}
#[unsafe(no_mangle)]
/// # Safety
/// Consumes one owned ticket reference exactly once.
pub unsafe extern "C" fn moonread_ui_release(p: *const AtomicBool) {
    unsafe { Arc::decrement_strong_count(p) }
}
#[unsafe(no_mangle)]
/// # Safety
/// Ticket and both zero-terminated UTF-8 inputs are borrowed for the duration of this call.
pub unsafe extern "C" fn moonread_ui_evaluate(
    src: *const c_char,
    input: *const c_char,
    partial: i32,
    ticket: *const AtomicBool,
) -> *mut c_char {
    let s = unsafe { CStr::from_ptr(src) }.to_str().unwrap_or_default();
    let i = unsafe { CStr::from_ptr(input) }
        .to_str()
        .unwrap_or_default();
    let token = unsafe {
        Arc::increment_strong_count(ticket);
        Arc::from_raw(ticket)
    };
    let out =
        evaluate_live(s, i, partial != 0, token).unwrap_or_else(|e| json!({"error":e}).to_string());
    CString::new(out).unwrap_or_default().into_raw()
}

#[cfg(test)]
#[path = "live_tests.rs"]
mod tests;

/// # Safety
/// Accepts a result of moonread_ui_evaluate exactly once.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn moonread_ui_free(p: *mut c_char) {
    unsafe {
        drop(CString::from_raw(p));
    }
}
