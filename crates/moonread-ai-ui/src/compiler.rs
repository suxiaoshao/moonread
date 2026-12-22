//! Positive grammar. No model-owned span is used as JavaScript syntax.
//! Local names are encoded, property reads/writes and method calls are mediated.
use super::*;
use std::collections::HashSet;
use tree_sitter::{ParseOptions, Tree};

pub fn parse(src: &str, deadline: &dyn Fn() -> bool) -> R<Tree> {
    let mut p = Parser::new();
    p.set_language(&tree_sitter_javascript::LANGUAGE.into())
        .map_err(|_| "无法加载语法")?;
    let mut limit = |_: &tree_sitter::ParseState| {
        if deadline() {
            std::ops::ControlFlow::Break(())
        } else {
            std::ops::ControlFlow::Continue(())
        }
    };
    let mut bytes = |at: usize, _| src.as_bytes().get(at..).unwrap_or_default();
    let t = p
        .parse_with_options(
            &mut bytes,
            None,
            Some(ParseOptions::new().progress_callback(&mut limit)),
        )
        .ok_or("语法检查已停止")?;
    let r = t.root_node();
    if r.has_error() || r.named_child_count() != 1 {
        return Err("请生成完整的单一函数和界面");
    }
    let mut stack = vec![(r, 0)];
    let mut count = 0;
    while let Some((n, d)) = stack.pop() {
        count += 1;
        if count > 2400 || d > 42 || deadline() {
            return Err("语法超出预算");
        }
        if matches!(
            n.kind(),
            "optional_chain" | "html_comment" | "ERROR" | "using_declaration"
        ) {
            return Err("不支持注释或可选链");
        }
        for i in 0..n.child_count() {
            stack.push((n.child(i as u32).ok_or("语法缺失")?, d + 1));
        }
    }
    Ok(t)
}

fn key(v: &str) -> R<&str> {
    let valid = |c: char| c.is_ascii_alphabetic() || ('一'..='鿿').contains(&c);
    if v.is_empty()
        || v.len() > 48
        || !v.chars().next().is_some_and(valid)
        || !v
            .chars()
            .all(|c| valid(c) || c.is_ascii_digit() || c == '_')
        || matches!(
            v,
            "constructor"
                | "prototype"
                | "eval"
                | "Function"
                | "globalThis"
                | "Date"
                | "Reflect"
                | "Proxy"
                | "window"
                | "fetch"
                | "Object"
                | "JSON"
                | "toString"
                | "valueOf"
                | "toJSON"
                | "then"
        )
    {
        return Err("仅支持局部变量和普通字段");
    }
    Ok(v)
}
fn name(n: Node, s: &str) -> R<String> {
    if !matches!(n.kind(), "identifier" | "shorthand_property_identifier") {
        return Err("变量不可解构");
    }
    Ok(format!("v_{}", key(text(n, s))?))
}
fn string(v: &str) -> R<String> {
    let data: String = serde_json::from_str(v).map_err(|_| "请用双引号字符串")?;
    if data.len() > 1024 {
        return Err("文字过长");
    }
    Ok(json!(data).to_string())
}
fn items(n: Node) -> impl Iterator<Item = Node> {
    (0..n.named_child_count())
        .filter_map(move |i| n.named_child(i as u32))
        .filter(|c| !c.is_extra())
}
pub struct Compiler<'a> {
    pub src: &'a str,
    pub view: bool,
}
impl Compiler<'_> {
    pub fn update(&self, r: Node) -> R<String> {
        let n = child(r, 0)?;
        let s = self.src;
        if n.kind() != "function_declaration"
            || n.child(0).map(|x| x.kind()) != Some("function")
            || text(field(n, "name")?, s) != "update"
        {
            return Err("需要 update(state,event)");
        }
        let p = field(n, "parameters")?;
        if p.named_child_count() != 2
            || name(child(p, 0)?, s)? != "v_state"
            || name(child(p, 1)?, s)? != "v_event"
        {
            return Err("需要 state 和 event 两个参数");
        }
        self.stmt(field(n, "body")?)
    }
    pub fn layout(&self, r: Node) -> R<String> {
        let st = child(r, 0)?;
        if st.kind() != "expression_statement" || st.named_child_count() != 1 {
            return Err("需要一个 VStack");
        }
        let n = child(st, 0)?;
        if n.kind() != "jsx_element" || unpack(n, self.src)?.0 != "VStack" {
            return Err("根必须为 VStack");
        }
        self.expr(n)
    }
    fn stmt(&self, n: Node) -> R<String> {
        let s = self.src;
        let ex = |m| self.expr(m);
        match n.kind() {
            "statement_block" => Ok(format!(
                "{{tick();{}}}",
                items(n).map(|v| self.stmt(v)).collect::<R<String>>()?
            )),
            "empty_statement" => Ok(";".into()),
            "lexical_declaration" => {
                let kind = match text(field(n, "kind")?, s) {
                    "let" => "let",
                    "const" => "const",
                    _ => return Err("声明不支持"),
                };
                let mut code = String::new();
                for decl in items(n) {
                    if decl.kind() != "variable_declarator" {
                        return Err("无效的声明");
                    }
                    code.push_str(&format!(
                        "{kind} {}={};",
                        name(field(decl, "name")?, s)?,
                        ex(field(decl, "value")?)?
                    ));
                }
                Ok(code)
            }
            "return_statement" if n.named_child_count() == 1 => {
                Ok(format!("return {};", ex(child(n, 0)?)?))
            }
            "expression_statement" => Ok(format!("{};", ex(child(n, 0)?)?)),
            "if_statement" => {
                let mut code = format!(
                    "if({}){{{}}}",
                    ex(field(n, "condition")?)?,
                    self.stmt(field(n, "consequence")?)?
                );
                if let Some(a) = n.child_by_field_name("alternative") {
                    code.push_str(&format!("else{{{}}}", self.stmt(child(a, 0)?)?))
                }
                Ok(code)
            }
            "for_in_statement"
                if text(field(n, "operator")?, s) == "of"
                    && n.child_by_field_name("kind").is_some() =>
            {
                Ok(format!(
                    "for(const {} of array({}).slice()){{tick();{}}}",
                    name(field(n, "left")?, s)?,
                    ex(field(n, "right")?)?,
                    self.stmt(field(n, "body")?)?
                ))
            }
            "for_statement" => {
                let init = field(n, "initializer")?;
                if init.kind() != "lexical_declaration" || init.named_child_count() != 1 {
                    return Err("循环必须初始化单一计数器");
                }
                Ok(format!(
                    "for({}{};{}){{tick();{}}}",
                    self.stmt(init)?,
                    ex(field(n, "condition")?)?,
                    ex(field(n, "increment")?)?,
                    self.stmt(field(n, "body")?)?
                ))
            }
            "break_statement" if n.named_child_count() == 0 => Ok("break;".into()),
            "continue_statement" if n.named_child_count() == 0 => Ok("continue;".into()),
            _ => Err("只允许声明、条件、有限循环和返回"),
        }
    }
    fn member(&self, n: Node) -> R<(String, String)> {
        let obj = self.expr(field(n, "object")?)?;
        let k = match n.kind() {
            "member_expression" => json!(key(text(field(n, "property")?, self.src))?).to_string(),
            "subscript_expression" => {
                let idx = field(n, "index")?;
                if idx.kind() == "string" {
                    return Err("下标必须是数字");
                }
                format!("index({})", self.expr(idx)?)
            }
            _ => return Err("不是普通属性"),
        };
        Ok((obj, k))
    }
    fn assign(&self, n: Node, op: &str, rhs: String) -> R<String> {
        if self.view || !matches!(op, "=" | "+=" | "-=" | "*=" | "/=") {
            return Err("界面只读或赋值不支持");
        }
        if n.kind() == "identifier" {
            let var = name(n, self.src)?;
            return Ok(if op == "=" {
                format!("({var}={rhs})")
            } else {
                format!("({var}=scalar(scalar({var}){}scalar({rhs})))", &op[..1])
            });
        }
        if n.kind() == "member_expression" && text(field(n, "property")?, self.src) == "length" {
            return Err("不能设置数组长度");
        }
        let (obj, k) = self.member(n)?;
        Ok(format!("write({obj},{k},\"{op}\",{rhs})"))
    }
    fn arrow(&self, n: Node) -> R<String> {
        let args = if let Some(p) = n.child_by_field_name("parameter") {
            vec![name(p, self.src)?]
        } else {
            items(field(n, "parameters")?)
                .map(|m| name(m, self.src))
                .collect::<R<Vec<_>>>()?
        };
        if args.is_empty() || args.len() > 3 {
            return Err("回调参数过多");
        }
        let body = self.expr(field(n, "body")?)?;
        Ok(format!("(({})=>{{tick();return {body};}})", args.join(",")))
    }
    fn call(&self, n: Node) -> R<String> {
        let s = self.src;
        let f = field(n, "function")?;
        if f.kind() == "identifier" && text(f, s) == "parseInt" {
            let args = field(n, "arguments")?;
            if args.kind() != "arguments" || args.named_child_count() != 1 {
                return Err("只支持一元整数解析");
            }
            return Ok(format!(
                "scalar(parseInt(scalar({})))",
                self.expr(child(args, 0)?)?
            ));
        }
        if f.kind() != "member_expression" {
            return Err("只允许受限内建运算");
        }
        let obj = field(f, "object")?;
        let meth = text(field(f, "property")?, s);
        let args = field(n, "arguments")?;
        let cnt = args.named_child_count();
        if args.kind() != "arguments" || cnt > 12 {
            return Err("参数不合法");
        }
        if text(obj, s) == "Math" {
            if !(match meth {
                "ceil" | "floor" | "round" | "abs" => cnt == 1,
                "min" | "max" => cnt > 0,
                _ => false,
            }) {
                return Err("数学函数未开放");
            }
            if matches!(meth, "min" | "max")
                && cnt == 1
                && child(args, 0)?.kind() == "spread_element"
            {
                let values = self.expr(child(child(args, 0)?, 0)?)?;
                return Ok(format!("scalar(Math.{meth}(...numbers({values})))"));
            }
            let list = items(args)
                .map(|a| Ok(format!("scalar({})", self.expr(a)?)))
                .collect::<R<Vec<_>>>()?;
            return Ok(format!("scalar(Math.{meth}({}))", list.join(",")));
        }
        if meth == "trim" && cnt == 0 {
            return Ok(format!("trim({})", self.expr(obj)?));
        }
        let allowed = match meth {
            "map" | "filter" | "some" | "every" | "find" | "findIndex" => cnt == 1,
            "reduce" => cnt == 2,
            "join" => cnt <= 1,
            "slice" => cnt <= 2,
            "includes" | "indexOf" => cnt == 1,
            "push" | "unshift" => !self.view && cnt >= 1,
            "pop" | "shift" => !self.view && cnt == 0,
            "splice" => !self.view && cnt >= 1,
            _ => false,
        };
        if !allowed {
            return Err("数组方法或参数不支持");
        }
        let mut call = format!("method({},\"{meth}\"", self.expr(obj)?);
        for (i, a) in items(args).enumerate() {
            call.push(',');
            let callback = i == 0
                && matches!(
                    meth,
                    "map" | "filter" | "some" | "every" | "find" | "findIndex" | "reduce"
                );
            if callback && a.kind() != "arrow_function" {
                return Err("需要内联回调");
            }
            let code = if callback {
                self.arrow(a)?
            } else {
                self.expr(a)?
            };
            call.push_str(&code);
        }
        Ok(call + ")")
    }
    fn expr(&self, n: Node) -> R<String> {
        let s = self.src;
        let ex = |m| self.expr(m);
        let prop = |k| ex(field(n, k)?);
        match n.kind() {
            "parenthesized_expression" | "jsx_expression" if n.named_child_count() == 1 => {
                ex(child(n, 0)?)
            }
            "identifier" => name(n, s),
            "string" => string(text(n, s)),
            "number" => Ok(json!(num(
                serde_json::from_str(text(n, s)).map_err(|_| "数字无效")?
            )?)
            .to_string()),
            "null" => Ok("null".into()),
            "true" => Ok("true".into()),
            "false" => Ok("false".into()),
            "undefined" => Ok("undefined".into()),
            "array" => {
                let codes = items(n)
                    .map(|a| {
                        if a.kind() == "spread_element" {
                            Ok(format!("...array({})", ex(child(a, 0)?)?))
                        } else {
                            ex(a)
                        }
                    })
                    .collect::<R<Vec<_>>>()?;
                if codes.len() > 128 {
                    return Err("数组过长");
                }
                Ok(format!("array([{}])", codes.join(",")))
            }
            "object" => {
                let mut pairs = vec![];
                let mut seen = HashSet::new();
                for a in items(n) {
                    let (k, v) = match a.kind() {
                        "shorthand_property_identifier" => {
                            (key(text(a, s))?.to_string(), name(a, s)?)
                        }
                        "pair" => {
                            let key_node = field(a, "key")?;
                            let k = if key_node.kind() == "string" {
                                serde_json::from_str::<String>(text(key_node, s))
                                    .map_err(|_| "对象键无效")?
                            } else {
                                text(key_node, s).into()
                            };
                            key(&k)?;
                            (k, ex(field(a, "value")?)?)
                        }
                        _ => return Err("对象只接受普通字段"),
                    };
                    if !seen.insert(k.clone()) {
                        return Err("重复字段");
                    }
                    pairs.push(format!("\"{k}\":{v}"));
                }
                Ok(format!("({{{}}})", pairs.join(",")))
            }
            "member_expression" | "subscript_expression" => {
                let (a, k) = self.member(n)?;
                Ok(format!("read({a},{k})"))
            }
            "call_expression" => self.call(n),
            "assignment_expression" => self.assign(field(n, "left")?, "=", prop("right")?),
            "augmented_assignment_expression" => self.assign(
                field(n, "left")?,
                text(field(n, "operator")?, s),
                prop("right")?,
            ),
            "update_expression"
                if n.parent().is_some_and(|v| {
                    matches!(v.kind(), "for_statement" | "expression_statement")
                }) =>
            {
                let op = match text(field(n, "operator")?, s) {
                    "++" => "+=",
                    "--" => "-=",
                    _ => return Err("更新不支持"),
                };
                self.assign(field(n, "argument")?, op, "1".into())
            }
            "ternary_expression" => Ok(format!(
                "({}?{}:{})",
                prop("condition")?,
                prop("consequence")?,
                prop("alternative")?
            )),
            "binary_expression" => {
                let op = text(field(n, "operator")?, s);
                let (a, b) = (prop("left")?, prop("right")?);
                match op {
                    "&&" | "||" | "??" | "===" | "!==" => Ok(format!("({a} {op} {b})")),
                    "+" | "-" | "*" | "/" | "%" | "<" | ">" | "<=" | ">=" | "==" | "!=" => {
                        Ok(format!("scalar(scalar({a}) {op} scalar({b}))"))
                    }
                    _ => Err("运算未开放"),
                }
            }
            "unary_expression" => match text(field(n, "operator")?, s) {
                "!" => Ok(format!("(!{})", prop("argument")?)),
                "-" => Ok(format!("scalar(-scalar({}))", prop("argument")?)),
                _ => Err("一元运算不支持"),
            },
            "template_string" => {
                let mut out = "\"\"".to_owned();
                for item in items(n) {
                    let code = match item.kind() {
                        "string_fragment" => json!(text(item, s)).to_string(),
                        "template_substitution" if item.named_child_count() == 1 => {
                            format!("scalar({})", ex(child(item, 0)?)?)
                        }
                        _ => return Err("只支持简单插值"),
                    };
                    out = format!("scalar({out}+{code})")
                }
                Ok(out)
            }
            "jsx_self_closing_element" | "jsx_element" if self.view => {
                let (tag, attrs, kids) = unpack(n, s)?;
                let mut props = vec![];
                for (k, v) in attrs {
                    if !super::live::attribute(&tag, &k) {
                        return Err("标签的属性不支持");
                    }
                    props.push(format!("\"{k}\":{}", ex(v)?));
                }
                let body = kids.into_iter().map(ex).collect::<R<Vec<_>>>()?;
                Ok(format!(
                    "ui(\"{tag}\",{{{}}},[{}])",
                    props.join(","),
                    body.join(",")
                ))
            }
            _ => Err("超出本机局部语法"),
        }
    }
}
