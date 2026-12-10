//! On-device de-identification.
//!
//! Every byte of text bound for a cloud model passes through one `Redactor`.
//! Personal identifiers (names, places, schools, contact details, student and
//! account numbers, birth dates, card numbers, URLs, IPs) and education-record
//! details (course names and codes, grades and scores) are replaced
//! by stable tokens such as `[PERSON_1]`. The same original always maps to the
//! same token within a redactor, so the model can still match "call [PERSON_1]"
//! in a new ramble against "[PERSON_1] insurance forms" already on the list.
//! `restore` swaps tokens back on the device after the model answers.

use std::collections::HashMap;
use std::sync::{Arc, Mutex, OnceLock};

use regex::Regex;

#[cfg_attr(feature = "ffi", derive(uniffi::Enum))]
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum EntityKind {
    Person,
    Place,
    Organization,
    Email,
    Phone,
    Address,
    Url,
    IdNumber,
    BirthDate,
    Card,
    Ssn,
    Ip,
    /// A course name or code ("BIO 201", "Cell Biology").
    Course,
    /// A grade or score ("B+", "87%", "18/20").
    Grade,
}

impl EntityKind {
    fn label(self) -> &'static str {
        match self {
            EntityKind::Person => "PERSON",
            EntityKind::Place => "PLACE",
            EntityKind::Organization => "ORG",
            EntityKind::Email => "EMAIL",
            EntityKind::Phone => "PHONE",
            EntityKind::Address => "ADDRESS",
            EntityKind::Url => "URL",
            EntityKind::IdNumber => "ID",
            EntityKind::BirthDate => "DOB",
            EntityKind::Card => "CARD",
            EntityKind::Ssn => "SSN",
            EntityKind::Ip => "IP",
            EntityKind::Course => "COURSE",
            EntityKind::Grade => "GRADE",
        }
    }
}

/// An entity the platform found (Apple NLTagger / NSDataDetector) that the
/// regex detectors cannot see, e.g. personal names.
#[cfg_attr(feature = "ffi", derive(uniffi::Record))]
#[derive(Clone, Debug)]
pub struct Entity {
    pub text: String,
    pub kind: EntityKind,
}

/// What was hidden, without the original value: safe to show in the ledger.
#[cfg_attr(feature = "ffi", derive(uniffi::Record))]
#[derive(Clone, Debug, PartialEq)]
pub struct Finding {
    pub token: String,
    pub kind: EntityKind,
}

struct Detector {
    re: Regex,
    kind: EntityKind,
    /// Capture group holding the identifier (0 = whole match).
    group: usize,
}

fn detectors() -> &'static [Detector] {
    static D: OnceLock<Vec<Detector>> = OnceLock::new();
    D.get_or_init(|| {
        let d = |p: &str, kind, group| Detector { re: Regex::new(p).expect("valid regex"), kind, group };
        vec![
            d(r"(?i)\b[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}\b", EntityKind::Email, 0),
            d(r"(?i)\bhttps?://[^\s<>()]+|\bwww\.[^\s<>()]+", EntityKind::Url, 0),
            d(r"\b\d{3}-\d{2}-\d{4}\b", EntityKind::Ssn, 0),
            d(r"\b(?:\d[ -]?){12,18}\d\b", EntityKind::Card, 0),
            d(r"\b(?:\d{1,3}\.){3}\d{1,3}\b", EntityKind::Ip, 0),
            d(
                r"(?:\+\d{1,3}[\s.-]?)?(?:\(\d{3}\)|\b\d{3})[\s.-]?\d{3}[\s.-]?\d{4}\b",
                EntityKind::Phone,
                0,
            ),
            d(
                r"(?i)\b(?:dob|date of birth|born on|birthday is)\s*:?\s*(\d{1,2}[/.-]\d{1,2}[/.-]\d{2,4}|[a-z]+ \d{1,2}(?:st|nd|rd|th)?,? \d{4})",
                EntityKind::BirthDate,
                1,
            ),
            d(
                r"(?i)\b(?:mrn|medical record(?: number)?|patient id|member id|policy(?: number| no\.?)?|account(?: number| no\.?)?|acct|student id|insurance id|license(?: number)?|passport(?: number)?|routing(?: number)?)\s*(?:#|:|is|number)?\s*([A-Z0-9][A-Z0-9-]{3,})",
                EntityKind::IdNumber,
                1,
            ),
            d(
                r"\b\d{1,6}\s+(?:[A-Z][A-Za-z0-9]*\.?\s+){1,4}(?:Street|St|Avenue|Ave|Road|Rd|Boulevard|Blvd|Lane|Ln|Drive|Dr|Court|Ct|Way|Place|Pl|Terrace|Circle|Parkway|Pkwy|Highway|Hwy)\b\.?",
                EntityKind::Address,
                0,
            ),
            // Course codes as schools write them: "BIO 201", "CS161", "ECON 102A", "CS 161-001".
            d(r"\b[A-Z]{2,5}\s?\d{2,4}[A-Z]?(?:-\d{1,3})?\b", EntityKind::Course, 0),
            // Scores: "87%", "92.5 %".
            d(r"\b\d{1,3}(?:\.\d+)?\s?%", EntityKind::Grade, 0),
            // "got a B+", "scored 18/20", "my grade is 72", "received an A-".
            d(
                r"(?i)\b(?:got|scored|received|earned|grade (?:is|was|of)|graded)\s+(?:an?\s+)?((?-i:[A-F][+-]?)|\d{1,3}(?:\.\d+)?(?:\s?/\s?\d{1,3})?)(?:\b|$)",
                EntityKind::Grade,
                1,
            ),
        ]
    })
}

/// Record words whose following number is an identifier, not a course ("MRN 88A-1932").
const RECORD_LABELS: &[&str] = &["MRN", "SSN", "DOB", "SID"];

fn token_re() -> &'static Regex {
    static R: OnceLock<Regex> = OnceLock::new();
    R.get_or_init(|| {
        Regex::new(r"\[(?:PERSON|PLACE|ORG|EMAIL|PHONE|ADDRESS|URL|ID|DOB|CARD|SSN|IP|COURSE|GRADE)_\d+\]").unwrap()
    })
}

fn luhn(s: &str) -> bool {
    let digits: Vec<u32> = s.chars().filter_map(|c| c.to_digit(10)).collect();
    if digits.len() < 13 {
        return false;
    }
    let sum: u32 = digits
        .iter()
        .rev()
        .enumerate()
        .map(|(i, &d)| if i % 2 == 1 { let x = d * 2; if x > 9 { x - 9 } else { x } } else { d })
        .sum();
    sum % 10 == 0
}

#[derive(Default)]
struct State {
    forward: HashMap<String, String>,
    reverse: HashMap<String, String>,
    counters: HashMap<EntityKind, u32>,
    findings: Vec<Finding>,
}

#[cfg_attr(feature = "ffi", derive(uniffi::Object))]
#[derive(Default)]
pub struct Redactor {
    state: Mutex<State>,
}

#[cfg_attr(feature = "ffi", uniffi::export)]
impl Redactor {
    #[cfg_attr(feature = "ffi", uniffi::constructor)]
    pub fn new() -> Arc<Self> {
        Arc::new(Self::default())
    }

    /// Replace identifiers in `text` with tokens. `entities` adds spans the
    /// platform's NER found; every occurrence of each is replaced.
    pub fn redact(&self, text: String, entities: Vec<Entity>) -> String {
        let mut spans: Vec<(usize, usize, EntityKind)> = Vec::new();

        for det in detectors() {
            for caps in det.re.captures_iter(&text) {
                let Some(m) = caps.get(det.group) else { continue };
                if det.kind == EntityKind::Card && !luhn(m.as_str()) {
                    continue;
                }
                // "MRN 88A-1932" is a record number, not a course.
                if det.kind == EntityKind::Course {
                    let word: String = m.as_str().chars().take_while(|c| c.is_ascii_alphabetic()).collect();
                    if RECORD_LABELS.contains(&word.as_str()) {
                        continue;
                    }
                }
                spans.push((m.start(), m.end(), det.kind));
            }
        }

        let lower = text.to_lowercase();
        // Lowercasing can change byte lengths for some scripts; only use the
        // case-insensitive search when offsets line up.
        let same_layout = lower.len() == text.len();
        for e in &entities {
            let needle = e.text.trim();
            if needle.chars().count() < 2 {
                continue;
            }
            let (hay, pat) = if same_layout { (lower.as_str(), needle.to_lowercase()) } else { (text.as_str(), needle.to_string()) };
            let mut from = 0;
            while let Some(pos) = hay[from..].find(&pat) {
                let start = from + pos;
                let end = start + pat.len();
                let boundary = |i: Option<char>| i.map_or(true, |c| !c.is_alphanumeric());
                if boundary(text[..start].chars().last()) && boundary(text[end..].chars().next()) {
                    spans.push((start, end, e.kind));
                }
                from = end;
            }
        }

        // Earliest first; at equal start the longest wins; drop overlaps.
        spans.sort_by(|a, b| a.0.cmp(&b.0).then(b.1.cmp(&a.1)));
        let mut state = self.state.lock().unwrap();
        let mut out = String::with_capacity(text.len());
        let mut cursor = 0;
        for (start, end, kind) in spans {
            if start < cursor {
                continue;
            }
            out.push_str(&text[cursor..start]);
            out.push_str(&state.token_for(&text[start..end], kind));
            cursor = end;
        }
        out.push_str(&text[cursor..]);
        out
    }

    /// Put the originals back. Unknown tokens are left untouched.
    pub fn restore(&self, text: String) -> String {
        let state = self.state.lock().unwrap();
        token_re()
            .replace_all(&text, |c: &regex::Captures| {
                state.reverse.get(&c[0]).cloned().unwrap_or_else(|| c[0].to_string())
            })
            .into_owned()
    }

    /// Restore tokens inside every string of a JSON document (model output),
    /// keeping the JSON valid even when an original contains quotes.
    pub fn restore_json(&self, text: String) -> Result<String, crate::CoreError> {
        let mut value: serde_json::Value = serde_json::from_str(crate::extract_json(&text))
            .map_err(|e| crate::CoreError::Parse(format!("model output is not valid JSON: {e}")))?;
        self.restore_value(&mut value);
        Ok(value.to_string())
    }

    pub fn findings(&self) -> Vec<Finding> {
        self.state.lock().unwrap().findings.clone()
    }

    /// De-identify a tool result from an LMS (Canvas MCP, Canvas REST…).
    /// JSON is scrubbed field by field, following the canvas-mcp
    /// anonymization model, then every remaining string goes through
    /// `redact`. Anything that isn't JSON is redacted as plain text.
    pub fn redact_json(&self, text: String, entities: Vec<Entity>) -> String {
        match serde_json::from_str::<serde_json::Value>(text.trim()) {
            Ok(mut v) => {
                self.scrub(&mut v, false, &entities);
                v.to_string()
            }
            Err(_) => self.redact(text, entities),
        }
    }
}

// Field lists adapted from vishalsachdev/canvas-mcp `core/anonymization.py`
// (MIT, (c) 2025 Vishal Sachdev), extended with course and grade fields.
const PERSON_FIELDS: &[&str] =
    &["short_name", "sortable_name", "user_name", "author_name", "assessor_name", "grader_name", "login_id"];
const EMAIL_FIELDS: &[&str] = &["email", "primary_email", "unconfirmed_email", "contact_info"];
/// Person names only when the record is corroborated as a person.
const AMBIGUOUS_FIELDS: &[&str] = &["name", "display_name", "full_name", "unique_id"];
const DROP_FIELDS: &[&str] =
    &["sis_user_id", "integration_id", "sis_login_id", "sis_course_id", "bio", "pronouns", "pronunciation", "time_zone", "locale"];
const USER_SIGNALS: &[&str] =
    &["sortable_name", "short_name", "login_id", "email", "sis_user_id", "sis_login_id", "avatar_url", "avatar_image_url", "enrollments"];
const NOT_USER_MARKERS: &[&str] = &["course_code", "sis_course_id", "enrollment_term_id", "group_category_id"];
const USER_CONTAINERS: &[&str] = &[
    "user", "author", "assessor", "grader", "editor", "submitter", "participant", "participants", "student",
    "observed_user", "communication_channels", "pseudonyms",
];
const USER_ID_FIELDS: &[&str] = &["user_id", "author_id", "assessor_id", "grader_id", "student_id"];
const COURSE_FIELDS: &[&str] = &["course_code", "context_name", "course_name", "course"];
const GRADE_FIELDS: &[&str] = &[
    "score", "grade", "entered_score", "entered_grade", "current_score", "current_grade", "final_score", "final_grade",
    "computed_current_score", "computed_current_grade", "computed_final_score", "computed_final_grade",
    "unposted_current_score", "unposted_current_grade", "points_deducted", "assigned_grade", "draft_grade", "grade_percent",
];

impl Redactor {
    fn scrub(&self, v: &mut serde_json::Value, user_ctx: bool, entities: &[Entity]) {
        use serde_json::Value;
        match v {
            Value::Object(map) => {
                let has = |keys: &[&str]| keys.iter().any(|k| map.contains_key(*k));
                let is_user = user_ctx || (has(USER_SIGNALS) && !has(NOT_USER_MARKERS));
                let is_course = has(&["course_code", "sis_course_id", "enrollment_term_id"]);
                let keys: Vec<String> = map.keys().cloned().collect();
                for key in keys {
                    let k = key.to_lowercase();
                    let k = k.as_str();
                    if DROP_FIELDS.contains(&k) || k.contains("avatar") || (is_user && k == "address") {
                        map.remove(&key);
                        continue;
                    }
                    let Some(val) = map.get_mut(&key) else { continue };
                    let kind = if PERSON_FIELDS.contains(&k) || (is_user && AMBIGUOUS_FIELDS.contains(&k)) {
                        Some(EntityKind::Person)
                    } else if EMAIL_FIELDS.contains(&k) {
                        Some(EntityKind::Email)
                    } else if (COURSE_FIELDS.contains(&k) && !val.is_object()) || (is_course && k == "name") {
                        Some(EntityKind::Course)
                    } else if GRADE_FIELDS.contains(&k) && !val.is_object() {
                        Some(EntityKind::Grade)
                    } else if USER_ID_FIELDS.contains(&k) || (is_user && k == "id") {
                        Some(EntityKind::IdNumber)
                    } else {
                        None
                    };
                    match kind {
                        Some(kind) => self.tokenize(val, kind),
                        None => self.scrub(val, USER_CONTAINERS.contains(&k), entities),
                    }
                }
            }
            Value::Array(items) => items.iter_mut().for_each(|x| self.scrub(x, user_ctx, entities)),
            Value::String(s) => *s = self.redact(std::mem::take(s), entities.to_vec()),
            _ => {}
        }
    }

    fn tokenize(&self, v: &mut serde_json::Value, kind: EntityKind) {
        use serde_json::Value;
        let original = match v {
            Value::String(s) if !s.trim().is_empty() => s.clone(),
            Value::Number(n) => n.to_string(),
            Value::Null | Value::Bool(_) | Value::String(_) => return,
            Value::Array(_) | Value::Object(_) => {
                *v = Value::Null; // a structured value in an identity slot: drop it
                return;
            }
        };
        *v = Value::String(self.state.lock().unwrap().token_for(&original, kind));
    }
}

impl Redactor {
    fn restore_value(&self, v: &mut serde_json::Value) {
        match v {
            serde_json::Value::String(s) => *s = self.restore(std::mem::take(s)),
            serde_json::Value::Array(a) => a.iter_mut().for_each(|x| self.restore_value(x)),
            serde_json::Value::Object(o) => o.values_mut().for_each(|x| self.restore_value(x)),
            _ => {}
        }
    }
}

impl State {
    fn token_for(&mut self, original: &str, kind: EntityKind) -> String {
        let key = original.trim().to_lowercase();
        if let Some(t) = self.forward.get(&key) {
            return t.clone();
        }
        let n = self.counters.entry(kind).or_insert(0);
        *n += 1;
        let token = format!("[{}_{}]", kind.label(), n);
        self.forward.insert(key, token.clone());
        self.reverse.insert(token.clone(), original.trim().to_string());
        self.findings.push(Finding { token: token.clone(), kind });
        token
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn person(s: &str) -> Entity {
        Entity { text: s.into(), kind: EntityKind::Person }
    }

    #[test]
    fn hides_identifiers_and_restores_them() {
        let r = Redactor::new();
        let raw = "Call Maria Lopez at (555) 123-4567 or maria.lopez@uni.edu about MRN 88A-1932, \
                   she lives at 42 Elm Street. DOB 04/12/1999, SSN 123-45-6789, card 4111 1111 1111 1111.";
        let red = r.redact(raw.into(), vec![person("Maria Lopez")]);
        for leaked in ["Maria", "555", "maria.lopez", "88A-1932", "42 Elm", "04/12/1999", "123-45-6789", "4111"] {
            assert!(!red.contains(leaked), "{leaked} leaked in: {red}");
        }
        assert!(red.contains("[PERSON_1]") && red.contains("[PHONE_1]") && red.contains("[EMAIL_1]"));
        assert!(red.contains("[ID_1]") && red.contains("[ADDRESS_1]") && red.contains("[DOB_1]"));
        assert!(red.contains("[SSN_1]") && red.contains("[CARD_1]"));
        assert_eq!(r.restore(red), raw);
    }

    #[test]
    fn tokens_are_stable_across_texts() {
        let r = Redactor::new();
        let a = r.redact("email Jordan the notes".into(), vec![person("Jordan")]);
        let b = r.redact("JORDAN still owes me $20".into(), vec![person("Jordan")]);
        assert_eq!(a, "email [PERSON_1] the notes");
        assert_eq!(b, "[PERSON_1] still owes me $20");
        assert_eq!(r.findings().len(), 1);
        assert_eq!(r.restore("ask [PERSON_1] and [PERSON_9]".into()), "ask Jordan and [PERSON_9]");
    }

    #[test]
    fn hides_education_records() {
        let r = Redactor::new();
        let course = |s: &str| Entity { text: s.into(), kind: EntityKind::Course };
        let raw = "I got a B+ on the BIO 201 midterm, scored 18/20 on the Cell Biology quiz, my grade is 72 in CS161 \
                   and the final is worth 40%. Student ID 20481234. Also email Professor Alvarez.";
        let red = r.redact(raw.into(), vec![course("Cell Biology"), person("Alvarez")]);
        for leaked in ["B+", "BIO 201", "18/20", "Cell Biology", " 72 ", "CS161", "40%", "20481234", "Alvarez"] {
            assert!(!red.contains(leaked), "{leaked} leaked in: {red}");
        }
        assert!(red.contains("[COURSE_1]") && red.contains("[GRADE_1]") && red.contains("[ID_1]"));
        assert_eq!(r.restore(red), raw);
        // The same course in later context gets the same token.
        assert_eq!(r.redact("BIO 201 | Lab report".into(), vec![]), "[COURSE_1] | Lab report");
        // Course prefixes that look like record words, and section suffixes, are still courses.
        for code in ["ACCT 301", "POLS 101", "IDS 200", "CS 161-001", "BIO 201-02"] {
            let out = Redactor::new().redact(format!("{code} lab"), vec![]);
            assert!(out.starts_with("[COURSE_1]"), "{code} leaked: {out}");
        }
        // Record numbers after record words stay identifiers, not courses.
        assert_eq!(Redactor::new().redact("MRN 88A-1932".into(), vec![]), "MRN [ID_1]");
        // Ordinary words are not grades or courses.
        assert_eq!(r.redact("I got a new laptop, got an email, TODAY: 2026-12-04".into(), vec![]),
                   "I got a new laptop, got an email, TODAY: 2026-12-04");
    }

    #[test]
    fn scrubs_canvas_records_field_by_field() {
        let r = Redactor::new();
        let canvas = r#"[
          {"id": 12, "name": "Jane Doe", "sortable_name": "Doe, Jane", "email": "jdoe@uni.edu", "sis_user_id": "S123",
           "avatar_url": "https://x/a.png", "enrollments": [{"grades": {"current_score": 91.5, "current_grade": "A-"}}]},
          {"id": 5, "name": "Cell Biology", "course_code": "BIO 201"},
          {"assignment": {"name": "Lab 6: Enzymes", "points_possible": 20},
           "submission": {"score": 18, "grade": "18", "user_id": 12, "user": {"id": 12, "display_name": "Jane Doe"}},
           "body": "call me at 555-123-4567"}
        ]"#;
        let out = r.redact_json(canvas.into(), vec![]);
        for leaked in ["Jane", "Doe", "jdoe", "S123", "avatar", "91.5", "A-", "Cell Biology", "BIO 201", "555-123", "\"score\":18", ":12"] {
            assert!(!out.contains(leaked), "{leaked} leaked in: {out}");
        }
        assert!(out.contains("Lab 6: Enzymes"), "assignment titles stay readable: {out}");
        let v: serde_json::Value = serde_json::from_str(&out).unwrap();
        assert_eq!(v[0]["name"], v[2]["submission"]["user"]["display_name"], "same person, same token");
        assert_eq!(v[1]["course_code"], "[COURSE_1]");
        // Plain text falls back to text redaction.
        assert_eq!(r.redact_json("BIO 201 is due".into(), vec![]), "[COURSE_1] is due");
    }

    #[test]
    fn restore_json_keeps_json_valid() {
        let r = Redactor::new();
        r.redact("meet Dwayne \"The Rock\" Johnson".into(), vec![person("Dwayne \"The Rock\" Johnson")]);
        let out = r.restore_json("ok ```{\"ops\":[{\"op\":\"add\",\"title\":\"Meet [PERSON_1]\"}]}```".into()).unwrap();
        let v: serde_json::Value = serde_json::from_str(&out).unwrap();
        assert_eq!(v["ops"][0]["title"], "Meet Dwayne \"The Rock\" Johnson");
    }

    #[test]
    fn leaves_ordinary_task_text_alone() {
        let r = Redactor::new();
        let s = "Finish problem set 7 by Friday 11:59, read ch. 12, 3 things on the way home, buy 2 eggs";
        assert_eq!(r.redact(s.into(), vec![]), s);
        // Name embedded in a longer word is not a match.
        assert_eq!(r.redact("Annabelle".into(), vec![person("Anna")]), "Annabelle");
        // A random 16-digit number that fails Luhn is not a card.
        assert_eq!(r.redact("ref 1234 5678 9012 3456".into(), vec![]), "ref 1234 5678 9012 3456");
    }
}
