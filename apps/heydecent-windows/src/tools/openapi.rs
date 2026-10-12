//! OpenAPI 3 (and Swagger 2) specs, JSON or YAML, as tools: each operation becomes one tool whose input
//! is its path/query/header parameters plus a `body` for the request body.

use super::ToolCallResult;
use super::mcp::{ToolDescriptor, net_error, send};
use serde_json::{Map, Value, json};
use std::collections::HashSet;
use std::time::Duration;

#[derive(Clone, Debug)]
pub struct OpenApiSpec {
    pub title: Option<String>,
    /// `servers[0].url` (or Swagger's scheme + host + basePath), resolved against the spec's URL.
    pub server_url: Option<String>,
    pub operations: Vec<Operation>,
}

#[derive(Clone, Debug)]
pub struct Operation {
    /// Tool name: `operationId`, else `method_path`.
    pub name: String,
    pub method: String,
    pub path: String,
    pub description: String,
    pub parameters: Vec<Parameter>,
    /// The content type of the request body, when there is one.
    pub body_type: Option<String>,
    pub input_schema: Value,
}

impl Operation {
    pub fn read_only(&self) -> bool {
        self.method == "GET" || self.method == "HEAD"
    }
}

#[derive(Clone, Debug)]
pub struct Parameter {
    /// Property name in the tool input.
    pub key: String,
    /// Name on the wire.
    pub name: String,
    /// "path", "query" or "header".
    pub location: String,
    pub required: bool,
}

/// The input property that holds the request body.
pub const BODY_KEY: &str = "body";
const METHODS: [&str; 8] = ["get", "put", "post", "delete", "options", "head", "patch", "trace"];
const MAX_REF_DEPTH: usize = 5;

/// Parses a spec in JSON or YAML. `url` is where it came from, for relative server URLs.
pub fn parse(text: &str, url: Option<&str>) -> Result<OpenApiSpec, String> {
    let root = serde_json::from_str::<Value>(text)
        .ok()
        .or_else(|| serde_norway::from_str::<Value>(text).ok())
        .filter(Value::is_object)
        .ok_or("That isn't a JSON or YAML OpenAPI spec.")?;
    let paths = match root.get("paths") {
        Some(Value::Object(paths)) if root.get("openapi").is_some() || root.get("swagger").is_some() => paths,
        _ => return Err("No `openapi` version or `paths` found. Is this an OpenAPI spec?".into()),
    };
    let resolver = Resolver { root: &root };
    let consumes = root["consumes"].as_array();
    let mut ops = Vec::new();
    let mut used = HashSet::new();
    for (path, item) in paths {
        let Some(item) = resolver.deref(item, 0).and_then(Value::as_object) else { continue };
        let shared = item.get("parameters").and_then(Value::as_array).map_or(&[][..], Vec::as_slice);
        for method in METHODS {
            let Some(op) = item.get(method).and_then(Value::as_object) else { continue };
            let mut name = clean(op.get("operationId").and_then(Value::as_str).unwrap_or_default());
            if name.is_empty() {
                name = clean(&format!("{method}_{path}"));
            }
            let (mut unique, mut n) = (name.clone(), 2);
            while used.contains(&unique) {
                unique = format!("{name}_{n}");
                n += 1;
            }
            used.insert(unique.clone());
            ops.push(operation(op, unique, &method.to_uppercase(), path, shared, &resolver, consumes));
        }
    }
    Ok(OpenApiSpec {
        title: root["info"]["title"].as_str().map(str::to_owned),
        server_url: server_url(&root, url),
        operations: ops,
    })
}

fn operation(
    op: &Map<String, Value>,
    name: String,
    method: &str,
    path: &str,
    shared: &[Value],
    resolver: &Resolver,
    consumes: Option<&Vec<Value>>,
) -> Operation {
    // Operation parameters override path-level ones with the same name and location.
    let own = op.get("parameters").and_then(Value::as_array).map_or(&[][..], Vec::as_slice);
    let mut raw: Vec<&Map<String, Value>> = Vec::new();
    for p in shared.iter().chain(own) {
        let Some(param) = resolver.deref(p, 0).and_then(Value::as_object) else { continue };
        let Some(pname) = param.get("name").and_then(Value::as_str) else { continue };
        let location = param.get("in").and_then(Value::as_str);
        raw.retain(|r| !(r["name"].as_str() == Some(pname) && r.get("in").and_then(Value::as_str) == location));
        raw.push(param);
    }
    let mut properties = Map::new();
    let mut required: Vec<String> = Vec::new();
    let mut params = Vec::new();
    let mut body_type: Option<String> = None;
    let mut body_schema: Option<Value> = None;
    let mut body_required = false;
    const SKIPPED_HEADERS: [&str; 3] = ["authorization", "content-type", "accept"];
    for p in raw {
        let pname = p["name"].as_str().unwrap_or_default();
        let location = p.get("in").and_then(Value::as_str).unwrap_or_default();
        if location == "body" {
            // Swagger 2
            let types = op.get("consumes").and_then(Value::as_array).or(consumes);
            body_type = Some(types.and_then(|t| t.first()).and_then(Value::as_str).unwrap_or("application/json").to_owned());
            body_schema = Some(resolver.resolve(p.get("schema").unwrap_or(&json!({})), 0, &[]));
            body_required = p.get("required").and_then(Value::as_bool).unwrap_or(false);
            continue;
        }
        if !["path", "query", "header"].contains(&location) || (location == "header" && SKIPPED_HEADERS.contains(&pname.to_lowercase().as_str())) {
            continue;
        }
        let mut key = pname.to_owned();
        if properties.contains_key(&key) || key == BODY_KEY {
            key = format!("{location}_{pname}");
        }
        let source = p.get("schema").cloned().unwrap_or_else(|| swagger_schema(p));
        let mut schema = match resolver.resolve(&source, 0, &[]) {
            Value::Object(s) => s,
            _ => Map::new(),
        };
        if let Some(d) = p.get("description").and_then(Value::as_str)
            && !schema.contains_key("description")
        {
            schema.insert("description".into(), json!(d));
        }
        properties.insert(key.clone(), Value::Object(schema));
        let is_required = location == "path" || p.get("required").and_then(Value::as_bool).unwrap_or(false);
        if is_required {
            required.push(key.clone());
        }
        params.push(Parameter { key, name: pname.to_owned(), location: location.to_owned(), required: is_required });
    }
    if let Some(body) = op.get("requestBody").and_then(|b| resolver.deref(b, 0)).and_then(Value::as_object)
        && let Some(content) = body.get("content").and_then(Value::as_object)
    {
        let kind = content
            .keys()
            .find(|k| k.contains("json"))
            .or_else(|| content.keys().find(|k| *k == "application/x-www-form-urlencoded"))
            .or_else(|| content.keys().next());
        if let Some(kind) = kind {
            body_type = Some(kind.clone());
            body_schema = Some(resolver.resolve(content[kind].get("schema").unwrap_or(&json!({})), 0, &[]));
            body_required = body.get("required").and_then(Value::as_bool).unwrap_or(false);
        }
    }
    if body_type.is_some() {
        properties.insert(BODY_KEY.into(), body_schema.unwrap_or_else(|| json!({})));
        if body_required {
            required.push(BODY_KEY.into());
        }
    }
    let mut schema = json!({ "type": "object", "properties": properties });
    if !required.is_empty() {
        schema["required"] = json!(required);
    }
    let summary = op.get("summary").and_then(Value::as_str).unwrap_or_default();
    let details = op.get("description").and_then(Value::as_str).unwrap_or_default();
    let mut text = [summary, details].into_iter().filter(|s| !s.is_empty()).collect::<Vec<_>>().join("\n\n");
    if text.chars().count() > 1000 {
        text = text.chars().take(1000).chain(Some('…')).collect();
    }
    if !text.is_empty() {
        text.push_str("\n\n");
    }
    text.push_str(&format!("{method} {path}"));
    Operation {
        name,
        method: method.to_owned(),
        path: path.to_owned(),
        description: text,
        parameters: params,
        body_type,
        input_schema: schema,
    }
}

/// Swagger 2 keeps the schema keys on the parameter itself.
fn swagger_schema(p: &Map<String, Value>) -> Value {
    let mut s = Map::new();
    for k in ["type", "format", "items", "enum", "default", "minimum", "maximum"] {
        if let Some(v) = p.get(k) {
            s.insert(k.into(), v.clone());
        }
    }
    if s.get("type").and_then(Value::as_str) == Some("file") {
        s.insert("type".into(), json!("string"));
    }
    Value::Object(s)
}

fn server_url(root: &Value, spec_url: Option<&str>) -> Option<String> {
    let mut raw: Option<String> = None;
    if let Some(first) = root["servers"].as_array().and_then(|s| s.first())
        && let Some(url) = first["url"].as_str()
    {
        let mut url = url.to_owned();
        for (name, v) in first["variables"].as_object().into_iter().flatten() {
            if let Some(d) = v.get("default") {
                let d = d.as_str().map_or_else(|| d.to_string(), str::to_owned);
                url = url.replace(&format!("{{{name}}}"), &d);
            }
        }
        raw = Some(url);
    } else if let Some(host) = root["host"].as_str() {
        let scheme = root["schemes"].as_array().and_then(|s| s.first()).and_then(Value::as_str).unwrap_or("https");
        raw = Some(format!("{scheme}://{host}{}", root["basePath"].as_str().unwrap_or_default()));
    } else if let Some(base) = root["basePath"].as_str() {
        raw = Some(base.to_owned());
    }
    match raw.filter(|r| !r.is_empty()) {
        None => spec_url.map(|u| join_url(u, "/")),
        Some(r) if r.contains("://") => Some(r),
        Some(r) => spec_url.map(|u| join_url(u, &r)),
    }
}

/// `relative` resolved against `base` (RFC 3986, enough for server URLs).
fn join_url(base: &str, relative: &str) -> String {
    let scheme_end = base.find("://").map_or(0, |i| i + 3);
    let origin_end = base[scheme_end..].find(['/', '?', '#']).map_or(base.len(), |i| scheme_end + i);
    let origin = &base[..origin_end];
    if let Some(rest) = relative.strip_prefix("//") {
        return format!("{}//{rest}", &base[..scheme_end.saturating_sub(2)]);
    }
    let path = if relative.starts_with('/') {
        relative.to_owned()
    } else {
        let base_path = base[origin_end..].split(['?', '#']).next().unwrap_or_default();
        let dir = base_path.rfind('/').map_or("/", |i| &base_path[..=i]);
        format!("{dir}{relative}")
    };
    // Dot segments.
    let mut out: Vec<&str> = Vec::new();
    let segments: Vec<&str> = path.split('/').collect();
    for (i, seg) in segments.iter().enumerate() {
        let last = i == segments.len() - 1;
        match *seg {
            "." => {
                if last {
                    out.push("");
                }
            }
            ".." => {
                if out.len() > 1 {
                    out.pop();
                }
                if last {
                    out.push("");
                }
            }
            s => out.push(s),
        }
    }
    format!("{origin}{}", out.join("/"))
}

/// Letters, digits, `_` and `-`; everything else becomes `_` (runs of `_` collapsed, none at the ends).
pub fn clean(s: &str) -> String {
    let mapped: String = s.chars().map(|c| if c.is_ascii_alphanumeric() || c == '_' || c == '-' { c } else { '_' }).collect();
    let mut out = String::with_capacity(mapped.len());
    for c in mapped.chars() {
        if !(c == '_' && out.ends_with('_')) {
            out.push(c);
        }
    }
    out.trim_matches('_').to_owned()
}

// MARK: Requests

/// An HTTP request ready to send.
#[derive(Debug, PartialEq)]
pub struct Prepared {
    pub method: String,
    pub url: String,
    pub headers: Vec<(String, String)>,
    pub body: Option<Vec<u8>>,
}

impl Prepared {
    pub fn header(&self, name: &str) -> Option<&str> {
        self.headers.iter().find(|(k, _)| k.eq_ignore_ascii_case(name)).map(|(_, v)| v.as_str())
    }
}

/// Sets a header, replacing one with the same name (any case).
fn set_header(headers: &mut Vec<(String, String)>, name: &str, value: String) {
    headers.retain(|(k, _)| !k.eq_ignore_ascii_case(name));
    headers.push((name.to_owned(), value));
}

/// The HTTP request for `op` with `input` (the tool's JSON object).
pub fn request(op: &Operation, input: &Map<String, Value>, base_url: &str, headers: &[(String, String)]) -> Result<Prepared, String> {
    let mut path = op.path.clone();
    let mut query: Vec<(String, String)> = Vec::new();
    let mut extra: Vec<(String, String)> = Vec::new();
    for p in &op.parameters {
        let Some(value) = input.get(&p.key).filter(|v| !v.is_null()) else {
            if p.required {
                return Err(format!("Missing required parameter `{}`.", p.key));
            }
            continue;
        };
        match p.location.as_str() {
            "path" => path = path.replace(&format!("{{{}}}", p.name), &encode(&string(value), PATH_SAFE)),
            "query" => match value {
                Value::Array(list) => query.extend(list.iter().map(|v| (p.name.clone(), string(v)))),
                _ => query.push((p.name.clone(), string(value))),
            },
            _ => set_header(&mut extra, &p.name, string(value)),
        }
    }
    let base = base_url.trim().trim_matches('/');
    let scheme = base.split_once("://").map(|(s, _)| s);
    if !scheme.is_some_and(|s| !s.is_empty() && s.chars().all(|c| c.is_ascii_alphanumeric() || "+-.".contains(c))) || base.contains(char::is_whitespace) {
        return Err(format!("The base URL “{base_url}” isn't a full URL. Set one in Settings → Tools."));
    }
    let mut url = format!("{base}{}{path}", if path.starts_with('/') { "" } else { "/" });
    if !query.is_empty() {
        url.push(if url.contains('?') { '&' } else { '?' });
        url.push_str(&form(&query));
    }
    let mut out = vec![("Accept".to_owned(), "application/json, */*;q=0.5".to_owned())];
    for (k, v) in extra.into_iter().chain(headers.iter().cloned()) {
        set_header(&mut out, &k, v);
    }
    let mut body = None;
    if let Some(kind) = &op.body_type
        && let Some(value) = input.get(BODY_KEY).filter(|v| !v.is_null())
    {
        let (bytes, content_type) = match value {
            Value::Object(fields) if kind == "application/x-www-form-urlencoded" => {
                let pairs: Vec<(String, String)> = fields.iter().map(|(k, v)| (k.clone(), string(v))).collect();
                (form(&pairs).into_bytes(), kind.clone())
            }
            Value::String(text) if !kind.contains("json") => (text.clone().into_bytes(), kind.clone()),
            other => (other.to_string().into_bytes(), "application/json".to_owned()),
        };
        set_header(&mut out, "Content-Type", content_type);
        body = Some(bytes);
    }
    Ok(Prepared { method: op.method.clone(), url, headers: out, body })
}

/// A parameter value as it goes in a URL or header.
fn string(value: &Value) -> String {
    match value {
        Value::String(s) => s.clone(),
        Value::Bool(b) => b.to_string(),
        Value::Number(n) => n.to_string(),
        other => other.to_string(),
    }
}

/// Characters kept as-is in a path segment (RFC 3986 pchar, without `/`).
const PATH_SAFE: &str = "-._~!$&'()*+,;=:@";
/// Kept as-is in a query name or value: `&`, `=` and `+` are encoded, so servers read them literally.
const QUERY_SAFE: &str = "-._~!$'()*,;:@/?";

fn encode(text: &str, safe: &str) -> String {
    let mut out = String::with_capacity(text.len());
    for b in text.bytes() {
        if b.is_ascii_alphanumeric() || safe.as_bytes().contains(&b) {
            out.push(b as char);
        } else {
            out.push_str(&format!("%{b:02X}"));
        }
    }
    out
}

fn form(pairs: &[(String, String)]) -> String {
    pairs.iter().map(|(k, v)| format!("{}={}", encode(k, QUERY_SAFE), encode(v, QUERY_SAFE))).collect::<Vec<_>>().join("&")
}

// MARK: $ref

/// Resolves local `$ref`s (`#/components/...`, `#/definitions/...`), at most `MAX_REF_DEPTH` deep.
struct Resolver<'a> {
    root: &'a Value,
}

impl<'a> Resolver<'a> {
    /// Follows a `$ref` at the top of `node` only (for parameters, path items, bodies).
    fn deref(&self, node: &'a Value, hops: usize) -> Option<&'a Value> {
        let Some(reference) = node.get("$ref").and_then(Value::as_str) else { return Some(node) };
        if hops >= 8 {
            return None;
        }
        self.deref(self.lookup(reference)?, hops + 1)
    }

    fn resolve(&self, node: &Value, depth: usize, seen: &[&str]) -> Value {
        match node {
            Value::Object(dict) => {
                if let Some(reference) = dict.get("$ref").and_then(Value::as_str) {
                    let name = reference.rsplit('/').find(|s| !s.is_empty()).unwrap_or(reference);
                    return match self.lookup(reference) {
                        Some(target) if depth < MAX_REF_DEPTH && !seen.contains(&reference) => {
                            let seen: Vec<&str> = seen.iter().copied().chain(Some(reference)).collect();
                            self.resolve(target, depth + 1, &seen)
                        }
                        _ => json!({ "description": format!("A {name} object (not expanded).") }),
                    };
                }
                const DROPPED: [&str; 5] = ["example", "examples", "xml", "externalDocs", "discriminator"];
                Value::Object(
                    dict.iter()
                        .filter(|(k, _)| !DROPPED.contains(&k.as_str()) && !k.starts_with("x-"))
                        .map(|(k, v)| (k.clone(), self.resolve(v, depth, seen)))
                        .collect(),
                )
            }
            Value::Array(list) => Value::Array(list.iter().map(|v| self.resolve(v, depth, seen)).collect()),
            other => other.clone(),
        }
    }

    fn lookup(&self, reference: &str) -> Option<&'a Value> {
        let mut node = self.root;
        for raw in reference.strip_prefix("#/")?.split('/').filter(|s| !s.is_empty()) {
            let key = percent_decode(&raw.replace("~1", "/").replace("~0", "~"));
            node = node.as_object()?.get(&key)?;
        }
        Some(node)
    }
}

fn percent_decode(s: &str) -> String {
    let bytes = s.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        let hex = |b: u8| (b as char).to_digit(16);
        if bytes[i] == b'%'
            && i + 2 < bytes.len()
            && let (Some(h), Some(l)) = (hex(bytes[i + 1]), hex(bytes[i + 2]))
        {
            out.push((h * 16 + l) as u8);
            i += 3;
        } else {
            out.push(bytes[i]);
            i += 1;
        }
    }
    String::from_utf8(out).unwrap_or_else(|_| s.to_owned())
}

// MARK: Connection

/// A spec's operations as a tool connection.
pub struct OpenApiConnection {
    pub spec: OpenApiSpec,
    pub base_url: Option<String>,
    /// Auth headers, already filled in.
    pub headers: Vec<(String, String)>,
}

impl OpenApiConnection {
    pub fn tools(&self) -> Vec<ToolDescriptor> {
        self.spec
            .operations
            .iter()
            .map(|op| ToolDescriptor {
                name: op.name.clone(),
                description: op.description.clone(),
                input_schema: op.input_schema.clone(),
                read_only: op.read_only(),
            })
            .collect()
    }

    /// `Err` only when the request couldn't be sent (network); HTTP errors are error results.
    pub fn call(&self, name: &str, arguments: &Value) -> Result<ToolCallResult, String> {
        let Some(op) = self.spec.operations.iter().find(|o| o.name == name) else {
            return Ok(ToolCallResult::error(format!("No operation named {name}.")));
        };
        let Some(base) = self.base_url.as_ref().or(self.spec.server_url.as_ref()) else {
            return Ok(ToolCallResult::error("This spec has no server URL. Add a base URL in Settings → Tools."));
        };
        let empty = Map::new();
        let input = match arguments {
            Value::Null => &empty,
            Value::Object(input) => input,
            _ => return Ok(ToolCallResult::error(format!("The input for {name} must be a JSON object."))),
        };
        let prepared = match request(op, input, base, &self.headers) {
            Ok(p) => p,
            Err(e) => return Ok(ToolCallResult::error(e)),
        };
        let mut builder = ureq::http::Request::builder().method(prepared.method.as_str()).uri(&prepared.url);
        for (k, v) in &prepared.headers {
            builder = builder.header(k, v);
        }
        let timeout = Duration::from_secs(120);
        let unsendable = |_| "Couldn't build a request for this operation (a header or the address isn't valid).".to_owned();
        let sent = match prepared.body {
            Some(body) => send(builder.body(body).map_err(unsendable)?, timeout),
            None => send(builder.body(()).map_err(unsendable)?, timeout),
        };
        let mut response = sent.map_err(|e| net_error(&e, name, timeout))?;
        let status = response.status();
        let kind = response.headers().get("content-type").and_then(|v| v.to_str().ok()).unwrap_or_default().to_owned();
        let data = response.body_mut().with_config().limit(32 * 1024 * 1024).read_to_vec().map_err(|e| net_error(&e, name, timeout))?;
        let textual = kind.is_empty()
            || ["json", "text", "xml", "javascript", "yaml", "html", "csv", "x-www-form-urlencoded"].iter().any(|t| kind.contains(t));
        let body = if textual { String::from_utf8_lossy(&data).into_owned() } else { format!("[{kind} response, {} bytes, not shown]", data.len()) };
        let code = status.as_u16();
        if status.is_success() {
            return Ok(ToolCallResult::ok(if body.is_empty() { format!("HTTP {code} (empty body)") } else { body }));
        }
        let reason = status.canonical_reason().unwrap_or_default().to_lowercase();
        Ok(ToolCallResult::error(format!("HTTP {code} {reason}{}", if body.is_empty() { String::new() } else { format!("\n{body}") })))
    }

    /// Loads a spec from pasted text or a URL.
    pub fn load(text: Option<&str>, url: Option<&str>) -> Result<OpenApiSpec, String> {
        if let Some(text) = text.filter(|t| !t.trim().is_empty()) {
            return parse(text, None);
        }
        let url = url.map(str::trim).filter(|u| u.starts_with("http://") || u.starts_with("https://")).ok_or("Add a spec URL or paste the spec.")?;
        let timeout = Duration::from_secs(15);
        let request = ureq::http::Request::get(url).header("Accept", "application/json").body(()).map_err(|_| "Add a spec URL or paste the spec.")?;
        let mut response = send(request, timeout).map_err(|e| net_error(&e, "Downloading the spec", timeout))?;
        if !response.status().is_success() {
            return Err(format!("Couldn't download the spec (HTTP {}).", response.status().as_u16()));
        }
        let data = response.body_mut().with_config().limit(32 * 1024 * 1024).read_to_vec().map_err(|e| net_error(&e, "Downloading the spec", timeout))?;
        parse(&String::from_utf8_lossy(&data), Some(url))
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use crate::tools::mcp::tests::serve;

    pub const PET_SPEC: &str = r##"
    {"openapi":"3.0.3","info":{"title":"Pets"},
     "servers":[{"url":"https://{region}.pets.selftest.invalid/v1","variables":{"region":{"default":"eu"}}}],
     "paths":{
      "/pets/{petId}":{
        "parameters":[{"name":"petId","in":"path","required":true,"schema":{"type":"string"}}],
        "get":{"operationId":"getPet","summary":"Get a pet","parameters":[
          {"name":"fields","in":"query","schema":{"type":"array","items":{"type":"string"}}},
          {"name":"verbose","in":"query","schema":{"type":"boolean"}},
          {"$ref":"#/components/parameters/Trace"},
          {"name":"Authorization","in":"header","schema":{"type":"string"}}]},
        "delete":{"summary":"Delete a pet"}},
      "/pets":{"post":{"operationId":"createPet","requestBody":{"required":true,
        "content":{"application/json":{"schema":{"$ref":"#/components/schemas/Pet"}}}}}}},
     "components":{
      "parameters":{"Trace":{"name":"X-Trace","in":"header","description":"Trace ID","schema":{"type":"string"}}},
      "schemas":{
       "Pet":{"type":"object","required":["name"],"example":{"name":"Rex"},"properties":{
         "name":{"type":"string"},"owner":{"$ref":"#/components/schemas/Owner"},
         "friends":{"type":"array","items":{"$ref":"#/components/schemas/Pet"}}}},
       "Owner":{"type":"object","properties":{"name":{"type":"string"}}}}}}
    "##;

    fn op<'a>(spec: &'a OpenApiSpec, name: &str) -> &'a Operation {
        spec.operations.iter().find(|o| o.name == name).unwrap()
    }

    fn input(v: Value) -> Map<String, Value> {
        v.as_object().unwrap().clone()
    }

    #[test]
    fn conversion() {
        let spec = parse(PET_SPEC, None).unwrap();
        let mut names: Vec<_> = spec.operations.iter().map(|o| o.name.as_str()).collect();
        names.sort_unstable();
        assert_eq!(names, ["createPet", "delete_pets_petId", "getPet"], "one tool per operation");
        assert_eq!(spec.server_url.as_deref(), Some("https://eu.pets.selftest.invalid/v1"), "server variables filled");
        let (get, del, post) = (op(&spec, "getPet"), op(&spec, "delete_pets_petId"), op(&spec, "createPet"));
        assert!(get.read_only() && !del.read_only() && !post.read_only());
        let gp = get.input_schema["properties"].as_object().unwrap();
        assert_eq!(gp.keys().collect::<Vec<_>>(), ["X-Trace", "fields", "petId", "verbose"], "path + query + header params");
        assert_eq!(get.input_schema["required"], json!(["petId"]), "path params required");
        assert_eq!(gp["X-Trace"]["description"], "Trace ID", "$ref parameter + description");
        assert!(get.description.contains("Get a pet") && get.description.ends_with("GET /pets/{petId}"));
        let body = &post.input_schema["properties"]["body"];
        assert_eq!(body["required"], json!(["name"]), "body $ref resolved");
        assert!(body["properties"]["owner"]["properties"]["name"].is_object());
        assert_eq!(post.input_schema["required"], json!(["body"]), "body required");
        assert!(body.get("example").is_none(), "examples dropped");
        // Recursion stops instead of looping.
        let (mut depth, mut node) = (0, body);
        while node["properties"]["friends"]["items"].is_object() {
            depth += 1;
            node = &node["properties"]["friends"]["items"];
        }
        assert!((1..=6).contains(&depth), "recursive $ref is cut at depth {depth}");
    }

    #[test]
    fn requests() {
        let spec = parse(PET_SPEC, None).unwrap();
        let (get, post) = (op(&spec, "getPet"), op(&spec, "createPet"));
        let base = spec.server_url.as_deref().unwrap();
        let r = request(get, &input(json!({ "petId": "a b/c", "fields": ["x", "y+z"], "verbose": true, "X-Trace": "t1" })), base, &[("Authorization".into(), "Bearer tok".into())]).unwrap();
        assert_eq!(r.url, "https://eu.pets.selftest.invalid/v1/pets/a%20b%2Fc?fields=x&fields=y%2Bz&verbose=true");
        assert_eq!((r.header("X-Trace"), r.header("Authorization"), r.method.as_str()), (Some("t1"), Some("Bearer tok"), "GET"));
        let r = request(post, &input(json!({ "body": { "name": "Rex", "owner": { "name": "Tanvir" } } })), "https://override.selftest.invalid/api/", &[("X-Api-Key".into(), "k".into())]).unwrap();
        let sent: Value = serde_json::from_slice(r.body.as_deref().unwrap()).unwrap();
        assert_eq!(r.url, "https://override.selftest.invalid/api/pets", "base override");
        assert_eq!((r.method.as_str(), sent["name"].as_str(), r.header("Content-Type"), r.header("X-Api-Key")), ("POST", Some("Rex"), Some("application/json"), Some("k")));
        let missing = request(get, &Map::new(), base, &[]).unwrap_err();
        assert!(missing.contains("petId"), "missing path param is an error");
        assert!(request(get, &input(json!({ "petId": "1" })), "example.com/api", &[]).unwrap_err().contains("isn't a full URL"));
    }

    #[test]
    fn swagger_and_yaml() {
        let swagger = r##"{"swagger":"2.0","info":{"title":"Old"},"host":"old.selftest.invalid","basePath":"/api","schemes":["https"],
         "paths":{"/notes":{"post":{"parameters":[{"name":"note","in":"body","required":true,"schema":{"$ref":"#/definitions/Note"}}]},
                             "get":{"parameters":[{"name":"limit","in":"query","type":"integer"}]}}},
         "definitions":{"Note":{"type":"object","properties":{"text":{"type":"string"}}}}}"##;
        let old = parse(swagger, None).unwrap();
        assert_eq!(old.server_url.as_deref(), Some("https://old.selftest.invalid/api"));
        let post = old.operations.iter().find(|o| o.method == "POST").unwrap();
        assert!(post.input_schema["properties"]["body"]["properties"]["text"].is_object());
        let get = op(&old, "get_notes");
        assert_eq!(get.input_schema["properties"]["limit"]["type"], "integer");

        let yaml = "openapi: 3.0.0\ninfo:\n  title: Y\nservers:\n  - url: /v2\npaths:\n  /items:\n    get:\n      operationId: listItems\n      responses:\n        200:\n          description: ok\n";
        let spec = parse(yaml, Some("https://api.selftest.invalid/specs/openapi.yaml")).unwrap();
        assert_eq!(spec.operations[0].name, "listItems", "YAML specs read the same way");
        assert_eq!(spec.server_url.as_deref(), Some("https://api.selftest.invalid/v2"), "relative server URL");
        assert!(parse("just words", None).is_err());
        assert!(parse(r#"{"info":{}}"#, None).unwrap_err().contains("Is this an OpenAPI spec?"));
    }

    #[test]
    fn urls_and_names() {
        assert_eq!(join_url("https://a.test/specs/x.json", "../v1/"), "https://a.test/v1/");
        assert_eq!(join_url("https://a.test/specs/x.json", "/"), "https://a.test/");
        assert_eq!(join_url("https://a.test/specs/x.json", "api"), "https://a.test/specs/api");
        assert_eq!(clean("get_/pets/{petId}"), "get_pets_petId");
        assert_eq!(clean("Größe lesen"), "Gr_e_lesen");
    }

    #[test]
    fn calls() {
        let (url, log) = serve(|r| {
            if r.path == "/v1/pets/7" {
                (200, vec![("Content-Type", "application/json".into())], r#"{"id":"7","name":"Rex"}"#.into())
            } else {
                (404, vec![("Content-Type", "text/plain".into())], "no such pet".into())
            }
        });
        let spec = parse(PET_SPEC, None).unwrap();
        let connection = OpenApiConnection { spec, base_url: Some(format!("{url}/v1")), headers: vec![("X-Api-Key".into(), "key-1".into())] };
        let good = connection.call("getPet", &json!({ "petId": "7" })).unwrap();
        assert!(!good.is_error && good.text.contains("Rex"), "{}", good.text);
        assert_eq!(crate::tools::mcp::lock(&log).last().unwrap().headers.get("x-api-key").map(String::as_str), Some("key-1"));
        let bad = connection.call("getPet", &json!({ "petId": "8" })).unwrap();
        assert!(bad.is_error && bad.text.starts_with("HTTP 404 not found") && bad.text.contains("no such pet"), "{}", bad.text);
        assert!(connection.call("getPet", &json!({})).unwrap().is_error, "bad input is an error result");
        assert!(connection.call("getPet", &json!([1])).unwrap().is_error);
    }
}
