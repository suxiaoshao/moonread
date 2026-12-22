"use strict";
// The compiler emits calls to these functions. Identifiers from the input have a separate namespace.
let fuel=16000, nodes=0;
function check(ok){ if(!ok) throw 1; }
function tick(){ check(--fuel>0); }
function scalar(x){
  tick();
  check(x==null || typeof x==="boolean" ||
    (typeof x==="string" && x.length<=1024) ||
    (typeof x==="number" && Number.isFinite(x) && Math.abs(x)<=1e9));
  return x;
}
function array(a){ tick(); check(Array.isArray(a) && a.length<=128); return a; }
function numbers(a){
  array(a);
  for(const n of a) check(typeof scalar(n)==="number");
  return a;
}
function read(a,k){
  tick();
  if(Array.isArray(a)||typeof a==="string"){
    if(k==="length") return a.length;
    check(Number.isInteger(k)); return k>=0 && k<a.length ? a[k] : undefined;
  }
  check(a && typeof a==="object" && typeof k==="string");
  return Object.hasOwn(a,k) ? a[k] : undefined;
}
function write(a,k,op,x){
  tick();
  if(Array.isArray(a)) check(Number.isInteger(k)&&k>=0&&k<=a.length&&k<128);
  else check(a && typeof a==="object" && typeof k==="string" && k!=="length");
  if(op==="=") return a[k]=x;
  const y=scalar(read(a,k));
  scalar(x);
  return a[k]=scalar(op==="+="?y+x:op==="-="?y-x:op==="*="?y*x:y/x);
}
function method(a,k,...xs){
  array(a);
  if(k==="join"){
    check(xs.length===0 || typeof xs[0]==="string");
    let size=(xs.length ? xs[0].length : 1)*a.length;
    for(const v of a) { scalar(v); size+=typeof v==="string"?v.length:0; }
    check(size<=2048);
  } else if(k==="splice" || k==="slice"){
    for(const n of xs.slice(0,2)) check(Number.isInteger(n));
  }
  const result=Array.prototype[k].apply(a,xs);
  array(a);
  if(typeof result==="string") scalar(result);
  if(Array.isArray(result)) array(result);
  return result;
}
function ui(tag,props,items){
  check(++nodes<=96);
  const children=[];
  for(const item of items){
    if(Array.isArray(item)){
      for(const n of item) {
        if(!n) continue;
        check(n.props && (n.props.id!==undefined || n.props.key!==undefined));
        children.push(n);
      }
    } else if(item) children.push(item);
    check(children.length<=96);
  }
  return {tag,props,children};
}
// Check each occurrence before JSON.stringify, even for DAGs and cycles.
function seal(data,maxDepth,maxSize){
  let size=0;
  function visit(x,d){
    tick(); check(d<=maxDepth && ++size<=maxSize);
    if(x && typeof x==="object"){
      if(Array.isArray(x)) array(x);
      const keys=Object.keys(x);
      check(keys.length<=128);
      for(const k of keys){size+=k.length;visit(x[k],d+1);}
    } else {
      check(x!==undefined);scalar(x);
      if(typeof x==="string") size+=x.length;
    }
    check(size<=maxSize);
  }
  visit(data,0);
  return data;
}
function index(n){check(Number.isInteger(n)); return n;}
function trim(s){check(typeof s==="string");return s.trim();}
