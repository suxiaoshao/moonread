use super::*;

#[test]
fn input_survives_a_chunk_that_also_starts_a_dynamic_list() {
    let src = stateful(
        r#"if(event.id==="add")s.items.push(event.value);"#,
        r#"<Entry id="add" label="写入"/>{s.items.map(x=><Text key={x} text={x}/>)}"#,
    );
    let part = &src[..src.find("map(").unwrap() + 4];
    let a = run(part, json!({}), true).unwrap();
    let b = run(part, event(&a, "add", json!("春")), true).unwrap();
    assert_eq!(b["view"]["children"].as_array().unwrap().len(), 1);
    let c = run(&src, json!({"state":b["state"]}), false).unwrap();
    assert_eq!(c["view"]["children"][1]["props"]["text"], "春");
    assert!(run(part, json!({}), false).is_err());
}

fn run(s: &str, request: Value, preview: bool) -> R<Value> {
    let out = evaluate_live(s, &request.to_string(), preview, Arc::default())?;
    serde_json::from_str(&out).map_err(|_| "解码失败")
}
fn stateful(expr: &str, view: &str) -> String {
    format!(
        r#"function update(state,event){{ const s=state||{{items:[],n:3}}; {expr} return s; }}
    <VStack>{view}</VStack>"#
    )
}
fn event(old: &Value, id: &str, val: Value) -> Value {
    json!({"state":old["state"],"event":{"id":id,"value":val}})
}
const CONTROL: &str = r#"<Slider id="a" label="数量" min={1} max={50} initial={s.n} unit="个"/>"#;

#[test]
fn partial_is_read_only_and_keeps_state() {
    let full = stateful(
        "if(event.id===\"a\")s.n=event.value; s.items.push(1);",
        &format!(r#"{CONTROL}<Metric label="合计" value={{s.n*2}} unit="页"/>"#),
    );
    let at = full.find("<Metric").unwrap();
    let first = run(&full[..at], json!({}), true).unwrap();
    assert!(run(&full[..at - 1], json!({}), true).is_err());
    let moved = run(&full[..at], event(&first, "a", json!(24)), true).unwrap();
    let last = run(&full, json!({"state":moved["state"]}), false).unwrap();
    assert_eq!(last["state"]["items"], json!([1, 1]));
    assert_eq!(last["view"]["children"][1]["props"]["value"], 48);
    assert!(run(&full[..at + 15], json!({}), false).is_err());
}
#[test]
fn event_must_match_rendered_controls() {
    let src = stateful(
        "if(event.id===\"add\")s.items.unshift(event.value);",
        &format!(
            r#"{CONTROL}<Entry id="add" label="添加" text="填写"/>{{s.items.map(x=><Text key={{x}} text={{x}}/>)}}"#
        ),
    );
    let first = run(&src, json!({}), false).unwrap();
    let text = json!("\"<Action id=\\>1");
    let next = run(&src, event(&first, "add", text.clone()), false).unwrap();
    assert_eq!(next["view"]["children"][2]["props"]["text"], text);
    for (k, v) in [
        ("a", json!(0)),
        ("a", json!(1.3)),
        ("add", json!(1)),
        ("add", json!("x".repeat(321))),
        ("other", Value::Null),
        ("add", text),
    ] {
        assert!(run(&src, event(&next, k, v), false).is_err());
    }
}
#[test]
fn daily_data_and_goal_edges() {
    for (data, ok) in [
        (r#"rows={[]}"#, true),
        (r#"rows={[["一",0],["二",44]]}"#, true),
        (r#"rows={[["一",null],["二",44]]}"#, true),
        (r#"rows={[["一",0],["一",44]]}"#, false),
        (r#"rows={[["一",0],["二"]]}"#, false),
        (r#"rows={[["一",true],["二",12]]}"#, false),
    ] {
        let s = stateful(
            "",
            &format!(
                r#"<Chart kind="bar" columns={{["日","值"]}} id="d" label="日" initial={{0}} {data}/><Metric label="时长" value={{null}}/><Bar label="日目标" value={{44}} max={{0}}/>"#
            ),
        );
        let v = run(&s, json!({}), false);
        assert_eq!(v.is_ok(), ok, "{v:?}");
        if let Ok(v) = v {
            assert!(run(&s, event(&v, "d", json!(2)), false).is_err())
        }
    }
}
#[test]
fn reject_unsafe_programs_even_in_dead_branches() {
    for stmt in [
        "eval(\"1\");",
        "s.__proto__=s;",
        "s.constructor();",
        "s[\"name\"]=42;",
        "function nope(){}",
        "fetch(\"test\");",
        "import(\"os\");",
        "s.n=globalThis;",
        "s.n=new Date();",
        "while(true){}",
        "s.n=s.items.map(x=>x.constructor);",
        "s.items.push(()=>1);",
        "s.items.sort();",
        "s.items.length=999;",
        "s.x=()=>1;",
    ] {
        let s = stateful(&format!("if(false){{{stmt}}}"), CONTROL);
        assert!(run(&s, json!({}), false).is_err(), "{stmt}");
    }
    for v in [
        "<WebView/>",
        r#"<Action label="a" id="a" url="bad"/>"#,
        r#"<Text text={s.items.pop()}/>"#,
        r#"<Action label="a" id="x"/><Action label="b" id="x"/>"#,
        r#"<VStack>{[1,2].map(x=><Text text="missing"/>)}</VStack>"#,
    ] {
        assert!(run(&stateful("", v), json!({}), false).is_err(), "{v}")
    }
}
#[test]
fn resource_bounds_and_cancellation() {
    for stmt in [
        "for(let i=0;i>=0;i++)s.n=3;",
        "s.x=1/0;",
        "s.items.push(s);",
        "s.items[100000]=1;",
        "for(let i=0;i<129;i++)s.items.push(1);",
        "let a=[1];for(let i=0;i<26;i++) a=[a,a];s.items=a;",
        "let x=\"a\";for(let i=0;i<16;i++) x=x+x;s.x=x;",
    ] {
        assert!(
            run(&stateful(stmt, CONTROL), json!({}), false).is_err(),
            "{stmt}"
        );
    }
    let src = stateful("", CONTROL);
    assert!(evaluate_live(&src, "{}", false, Arc::new(AtomicBool::new(true))).is_err());
    assert!(run(&src, json!({}), false).is_ok());
}
#[test]
fn loop_and_snapshot() {
    let src = stateful(
        r#"let total=0; for(const d of [1,2,3]) {total+=d;} s.n=total;
       if(event.id==="step") {s.items.push(s.n); s.items.unshift(s.n+1);}"#,
        r#"<Action id="step" label="下一步"/><Text text={s.items.join(" · ")}/>"#,
    );
    let first = run(&src, json!({}), false).unwrap();
    let second = run(&src, event(&first, "step", Value::Null), false).unwrap();
    assert_eq!(second["state"]["items"], json!([7, 6]));
}

#[test]
fn structured_components_limit_data_and_links() {
    for bad in [
        r#"<Table id="t" label="表" columns={["a","b"]} rows={[["a",{}]]} initial={0}/>"#,
        r#"<Timeline id="t" label="序" rows={[["A","B","ref"]]} initial={0}/>"#,
        r#"<Timeline id="t" label="序" rows={[["A","B"]]} source="guess" initial={0}/>"#,
        r#"<Chart id="t" kind="3d" label="图" columns={["X","A"]} rows={[]} initial={0}/>"#,
        r#"<Chart id="t" kind="pie" label="图" columns={["X","A","B"]} rows={[["a",1,2]]} initial={0}/>"#,
        r#"<Chart id="t" kind="scatter" label="图" columns={["X","Y"]} rows={[["a",1]]} initial={0}/>"#,
        r#"<Chart id="t" kind="bar" label="图" columns={["X","Y"]} rows={[["a",1]]} initial={1}/>"#,
    ] {
        assert!(run(&stateful("", bad), json!({}), false).is_err(), "{bad}")
    }
    for kind in [
        "line",
        "area",
        "scatter",
        "bar",
        "horizontal",
        "pie",
        "donut",
    ] {
        let view = format!(
            r#"<Chart id="t" kind="{kind}" label="图" columns={{["X","Y"]}} rows={{[[1,0],[2,5]]}} initial={{s.n}}/>"#
        );
        let src = stateful("s.n=event.id===\"t\" ? parseInt(event.value):0;", &view);
        let a = run(&src, json!({}), false).unwrap();
        let b = run(&src, event(&a, "t", json!(1)), false).unwrap();
        assert_eq!(b["state"]["n"], 1);
    }
}

#[test]
fn chart_numbers_are_bounded_and_conversion_is_view_only() {
    let src = stateful(
        r#"s.data=[["3","8"],["6",null]];"#,
        r#"<Chart id="p" label="点" kind="scatter" columns={["页","时间"]} rows={s.data} initial={0}/><Metric label="分钟" value={s.data[0][1]}/>"#,
    );
    let v = run(&src, json!({}), false).unwrap();
    assert_eq!(
        v["view"]["children"][0]["props"]["rows"],
        json!([[3, 8], [6, null]])
    );
    assert_eq!(v["view"]["children"][1]["props"]["value"], 8);
    assert_eq!(v["state"]["data"][0], json!(["3", "8"]));
    for invalid in ["", " ", "8分钟", "08", "8e13", "null", "false"] {
        assert!(
            run(
                &src.replace("\"8\"", &json!(invalid).to_string()),
                json!({}),
                false
            )
            .is_err()
        );
    }
    let extrema = stateful(
        "",
        r#"<Bar label="值" value={s.n} max={Math.max(...[9,7,12].map(v=>v))}/>"#,
    );
    assert_eq!(
        run(&extrema, json!({}), false).unwrap()["view"]["children"][0]["props"]["max"],
        12
    );
    assert!(
        run(
            &extrema.replace("[9,7,12]", "[9,null,12]"),
            json!({}),
            false
        )
        .is_err()
    );
}

#[test]
fn references_are_inert_and_native_work_is_bounded() {
    let view = r#"<Timeline id="t" label="线索" rows={[["甲","摘录"],["乙","说明"]]} initial={0} refs={["source:1",null]}/><Source ref="source:1"/>"#;
    let complete = run(&stateful("", view), json!({}), false).unwrap();
    assert_eq!(
        complete["view"]["children"][0]["props"]["refs"][1],
        Value::Null
    );
    assert!(run(&stateful("", &view.replace(",null", "")), json!({}), false).is_err());
    assert!(
        run(
            &stateful("", r#"<Source ref="source:1" url="other"/>"#),
            json!({}),
            false
        )
        .is_err()
    );
    assert!(
        run(
            &stateful("", "<Row><Row><Row/></Row></Row>"),
            json!({}),
            false
        )
        .is_err()
    );
    let many: String = (0..5)
        .map(|i| format!(r#"<Table id="t{i}" label="例" columns={{["键","值"]}} rows={{[]}}/>"#))
        .collect();
    assert!(run(&stateful("", &many), json!({}), false).is_err());
}

#[test]
fn graph_and_cards_share_selection_without_exposing_actions() {
    let body = r#"<Grid><Card id="card" title="人物" selected={s.n===1}><Flow><Icon name="person"/><Badge text="甲"/></Flow></Card></Grid>
    <Divider/><Stack><Text text="概览"/><Badge text="选中"/></Stack>
    <Graph id="graph" label="关系" nodes={[["a","甲"],["b","乙","source:1"]]} edges={[["a","b","同门","source:2"]]} initial={s.n}/>"#;
    let code = stateful(
        r#"if(!state)s.n=0;if(event.id==="card")s.n=1;if(event.id==="graph")s.n=event.value;"#,
        body,
    );
    let chunk = &code[..code.find("<Divider").unwrap()];
    let first = run(chunk, json!({}), true).unwrap();
    let second = run(chunk, event(&first, "card", Value::Null), true).unwrap();
    let third = run(&code, json!({"state":second["state"]}), false).unwrap();
    assert_eq!(third["view"]["children"][3]["props"]["initial"], 1);
    let link = run(&code, event(&third, "graph", json!(2)), false).unwrap();
    assert_eq!(link["state"]["n"], 2);
    for bad in [json!(3), json!(-1), json!("not-an-index")] {
        assert!(run(&code, event(&link, "graph", bad), false).is_err());
    }
    for bad in [
        body.replace("\"b\",\"同门\"", "\"c\",\"同门\""),
        body.replace("name=\"person\"", "name=\"url\""),
        body.replace("<Badge text=\"甲\"/>", "<Action id=\"a\" label=\"遮挡\"/>"),
        body.replace("<Badge text=\"选中\"/>", "<Source ref=\"some\"/>"),
    ] {
        assert!(run(&stateful("s.n=0;", &bad), json!({}), false).is_err());
    }
}

#[test]
fn flashcards_support_delayed_repetition_feedback_and_undo() {
    let code = stateful(
        r#"
        if(!state){s.items=[1,2,3,4,5];s.face=0;s.previous=[];}
        if(event.id==="deck" && event.value==="flip")s.face=1-s.face;
        if(event.id==="deck" && event.value==="miss"){s.previous=s.items.slice();const x=s.items.shift();s.items.splice(3,0,x);s.face=0;}
        if(event.id==="undo"){s.items=s.previous;s.face=0;}"#,
        r#"<Flashcard id="deck" label="练习" front={"题"+s.items[0]} back="答案" initial={s.face}/><Action id="undo" label="撤销"/>"#,
    );
    let a = run(&code, json!({}), false).unwrap();
    let b = run(&code, event(&a, "deck", json!("flip")), false).unwrap();
    assert_eq!(b["state"]["face"], 1);
    let c = run(&code, event(&b, "deck", json!("miss")), false).unwrap();
    assert_eq!(c["state"]["items"], json!([2, 3, 4, 1, 5]));
    let d = run(&code, event(&c, "undo", Value::Null), false).unwrap();
    assert_eq!(d["state"]["items"], json!([1, 2, 3, 4, 5]));
    assert!(run(&code, event(&a, "deck", json!("submit")), false).is_err());
}

#[test]
fn drawing_keeps_identity_across_missing_endpoints_and_appended_labels() {
    let body = r#"<Drawing id="map" size={[360,350]} label="图" initial={s.pick}>
        <Point key="a" at={[50,50]} text="甲"/>
        <Link key="ab" from="a" to="b" text="同行" via={[100,120]} ref="ref"/>
        <Point key="b" at={[230,210]} text="乙"/>
        <Path d={[["M",0,0],["Q",30,40,120,150],["C",120,160,140,150,160,130],["Z"]]} fill="soft"/>
        <Label pick="ab" text="一程" at={[130,130]}/>
        </Drawing>"#;
    let layout = |s: &str| {
        stateful(
            r#"if(!state)s.pick="ab";if(event.id==="map")s.pick=event.value;"#,
            s,
        )
    };
    let code = layout(body);
    let prefix = &code[..code.find("230,210").unwrap() + 4];
    let first = run(prefix, json!({}), true).unwrap();
    assert!(run(prefix, event(&first, "map", json!("ab")), true).is_err());
    let clicked = run(prefix, event(&first, "map", json!("a")), true).unwrap();
    let full = run(&code, json!({"state":clicked["state"]}), false).unwrap();
    assert_eq!(full["view"]["children"][0]["props"]["initial"], "a");
    let edge = run(&code, event(&full, "map", json!("ab")), false).unwrap();
    assert_eq!(edge["state"]["pick"], "ab");
    for bad in [json!(1), json!("absent"), json!("a\n")] {
        assert!(run(&code, event(&edge, "map", bad), false).is_err())
    }
    for bad in [
        body.replace("key=\"b\"", "key=\"a\""),
        body.replace("to=\"b\"", "to=\"z\""),
        body.replace("230,210", "361,210"),
        body.replace("\"Q\",30", "\"Q\""),
        body.replace("\"C\"", "\"A\""),
        body.replace("pick=\"ab\"", "pick=\"absent\""),
        body.replace("fill=\"soft\"", "fill=\"url\""),
        body.replace("130,130", "130,-1"),
        body.replace("</Drawing>", "<Source ref=\"a\"/></Drawing>"),
        body.replace(
            "</Drawing>",
            &format!(
                "{}{}",
                r#"<Label text="字" at={[10,10]}/>"#.repeat(64),
                "</Drawing>"
            ),
        ),
        body.replace(
            "</Drawing>",
            &format!(
                "{}{}",
                r#"<Path d={[["M",0,0],["L",1,1],["L",2,2],["Z"]]}/>"#.repeat(41),
                "</Drawing>"
            ),
        ),
    ] {
        assert!(run(&layout(&bad), json!({}), false).is_err())
    }
    assert!(
        run(
            &stateful("", r#"<Point key="x" text="甲" at={[1,2]}/>"#),
            json!({}),
            false
        )
        .is_err()
    );
}
