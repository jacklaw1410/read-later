//! Emit the XCTest method stubs from the reviewed benchmark manifest.
//!
//! XCTest keys a performance baseline by class and method, so each manifest
//! row needs its own method. The manifest is the matrix; this file is the
//! generated enumeration.

use std::collections::BTreeSet;

use crate::model::Manifest;

const HEADER: &str = "\
// Generated from {manifest} by tools/benchmark. Do not edit.
import XCTest
";

pub fn source(manifest: &Manifest, manifest_path: &str) -> Result<String, String> {
    let mut class_name: Option<&str> = None;
    let mut methods = String::new();
    let mut seen = BTreeSet::new();
    let mut last_arm: Option<&str> = None;
    let mut last_was_aggregate = false;

    for row in &manifest.rows {
        let (class, method) = split_test(&row.test)?;
        match class_name {
            Some(existing) if existing != class => {
                return Err(format!(
                    "manifest mixes test classes {existing} and {class}"
                ));
            }
            None => class_name = Some(class),
            _ => {}
        }
        validate_identifier(class, "class")?;
        validate_identifier(method, "method")?;
        if !method.starts_with("test") {
            return Err(format!("{method} is not an XCTest method"));
        }
        if !seen.insert(method.to_string()) {
            return Err(format!("duplicate test method {method}"));
        }
        validate_identifier(&row.arm, "arm")?;

        let is_aggregate = row.fixture == "aggregate";
        if !is_aggregate && last_was_aggregate {
            methods.push('\n');
        }
        if !is_aggregate
            && !last_was_aggregate
            && last_arm.is_some_and(|arm| arm != row.arm.as_str())
        {
            methods.push('\n');
        }
        let call = if is_aggregate {
            format!("try measure(.{})", row.arm)
        } else {
            format!(
                "try measure(.{}, fixture: \"{}\")",
                row.arm,
                escape(&row.fixture)
            )
        };
        methods.push_str(&format!(
            "    func {method}() throws {{\n        {call}\n    }}\n"
        ));
        last_arm = Some(&row.arm);
        last_was_aggregate = is_aggregate;
    }

    let class = class_name.ok_or_else(|| "the manifest has no rows".to_string())?;
    let base = class
        .strip_suffix("Tests")
        .map(|name| format!("{name}Harness"))
        .ok_or_else(|| format!("{class} must end with Tests to derive its harness"))?;
    let header = HEADER.replace("{manifest}", &escape_path(manifest_path));
    Ok(format!(
        "{header}\nfinal class {class}: {base} {{\n{methods}}}\n"
    ))
}

fn split_test(test: &str) -> Result<(&str, &str), String> {
    let (class, method) = test
        .split_once('/')
        .ok_or_else(|| format!("test must be Class/testMethod, got {test}"))?;
    let method = method.strip_suffix("()").unwrap_or(method);
    if class.is_empty() || method.is_empty() {
        return Err(format!("test must be Class/testMethod, got {test}"));
    }
    Ok((class, method))
}

fn validate_identifier(value: &str, kind: &str) -> Result<(), String> {
    if value
        .chars()
        .all(|ch| ch.is_ascii_alphanumeric() || ch == '_')
    {
        Ok(())
    } else {
        Err(format!("{kind} {value} is not a Swift identifier"))
    }
}

fn escape(value: &str) -> String {
    value.replace('\\', "\\\\").replace('"', "\\\"")
}

fn escape_path(value: &str) -> String {
    value.replace('\\', "\\\\")
}

#[cfg(test)]
mod tests {
    use super::source;
    use crate::model::{Manifest, ManifestRow};

    fn row(test: &str, arm: &str, fixture: &str) -> ManifestRow {
        ManifestRow {
            test: test.to_string(),
            metric: "metric".to_string(),
            arm: arm.to_string(),
            fixture: fixture.to_string(),
            gated: fixture == "aggregate",
        }
    }

    fn manifest(rows: Vec<ManifestRow>) -> Manifest {
        Manifest {
            schema: 1,
            suite: "stage".to_string(),
            configuration: "release".to_string(),
            harness: Default::default(),
            rows,
        }
    }

    #[test]
    fn emits_each_manifest_row_as_a_method() {
        let rows = manifest(vec![
            row(
                "StagePerformanceTests/testAggregateExtract()",
                "extract",
                "aggregate",
            ),
            row(
                "StagePerformanceTests/testExtract027Hn()",
                "extract",
                "027-hn",
            ),
            row("StagePerformanceTests/testPlan027Hn()", "plan", "027-hn"),
        ]);
        let text = source(&rows, "benchmarks/native/stage-rows.json").unwrap();
        assert!(text.contains("final class StagePerformanceTests: StagePerformanceHarness"));
        assert!(
            text.contains("func testAggregateExtract() throws {\n        try measure(.extract)")
        );
        assert!(text.contains(
            "func testExtract027Hn() throws {\n        try measure(.extract, fixture: \"027-hn\")"
        ));
        assert!(text.contains(
            "func testPlan027Hn() throws {\n        try measure(.plan, fixture: \"027-hn\")"
        ));
    }

    #[test]
    fn rejects_a_duplicate_method() {
        let rows = manifest(vec![
            row("StagePerformanceTests/testOne()", "extract", "aggregate"),
            row("StagePerformanceTests/testOne()", "plan", "aggregate"),
        ]);
        assert!(
            source(&rows, "manifest.json")
                .unwrap_err()
                .contains("duplicate")
        );
    }

    #[test]
    fn rejects_a_mixed_class() {
        let rows = manifest(vec![
            row("StagePerformanceTests/testOne()", "extract", "aggregate"),
            row("LaunchPerformanceTests/testTwo()", "launch", "aggregate"),
        ]);
        assert!(
            source(&rows, "manifest.json")
                .unwrap_err()
                .contains("mixes")
        );
    }
}
