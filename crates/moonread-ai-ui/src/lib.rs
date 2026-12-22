mod compiler;
mod live;
mod stream;
use serde_json::{Value, json};
use std::{
    collections::HashMap,
    ffi::{CStr, CString, c_char},
    time::{Duration, Instant},
};
use tree_sitter::{Node, Parser};
type R<T> = Result<T, &'static str>;
fn text<'s>(n: Node, s: &'s str) -> &'s str {
    &s[n.byte_range()]
}
fn child(n: Node, i: usize) -> R<Node> {
    n.named_child(i as u32).ok_or("缺少表达式")
}
fn field<'a>(n: Node<'a>, k: &str) -> R<Node<'a>> {
    n.child_by_field_name(k).ok_or("缺少参数")
}
fn num(v: Value) -> R<f64> {
    v.as_f64()
        .filter(|x| x.is_finite() && x.abs() < 1e12)
        .ok_or("数值无效")
}
type Tag<'a> = (String, Vec<(String, Node<'a>)>, Vec<Node<'a>>);
fn unpack<'a>(n: Node<'a>, s: &str) -> R<Tag<'a>> {
    let open = match n.kind() {
        "jsx_self_closing_element" => n,
        "jsx_element" => field(n, "open_tag")?,
        _ => return Err("仅接受 JSX 标签"),
    };
    let tag = text(field(open, "name")?, s);
    if !live::is_component(tag) {
        return Err("未知标签");
    }
    let mut attrs = vec![];
    for i in 1..open.named_child_count() {
        let a = child(open, i)?;
        if a.kind() != "jsx_attribute" {
            return Err("禁止展开属性");
        }
        let k = text(child(a, 0)?, s);
        if !live::attribute(tag, k) || attrs.iter().any(|(old, _)| old == k) {
            return Err("属性不合法");
        }
        attrs.push((k.to_owned(), child(a, 1)?));
    }
    let mut kids = vec![];
    if n.kind() == "jsx_element" {
        if text(field(field(n, "close_tag")?, "name")?, s) != tag {
            return Err("标签未匹配");
        }
        for i in 1..n.named_child_count() - 1 {
            let m = child(n, i)?;
            if m.kind() == "jsx_text" && text(m, s).trim().is_empty() {
                continue;
            }
            kids.push(m)
        }
    }
    Ok((tag.to_owned(), attrs, kids))
}
