use std::collections::BTreeSet;

use crate::model::Manifest;

struct Group<'a> {
    class: &'a str,
    method: &'a str,
    rows: Vec<&'a crate::model::ManifestRow>,
}

pub fn source(
    manifest: &Manifest,
    _manifest_path: &str,
    classes: Option<&[String]>,
) -> Result<String, String> {
    let mut groups: Vec<Group> = Vec::new();
    for row in &manifest.rows {
        let (class, method) = split_test(&row.test)?;
        if let Some(classes) = classes {
            if !classes.iter().any(|selected| selected == class) {
                continue;
            }
        }
        validate_identifier(class, "class")?;
        validate_identifier(method, "method")?;
        if !method.starts_with("test") {
            return Err(format!("{method} is not an XCTest method"));
        }
        match groups
            .iter_mut()
            .find(|group| group.class == class && group.method == method)
        {
            Some(group) => group.rows.push(row),
            None => groups.push(Group {
                class,
                method,
                rows: vec![row],
            }),
        }
    }
    if groups.is_empty() {
        return Err("the manifest has no rows".to_string());
    }

    let mut classes: Vec<&str> = Vec::new();
    for group in &groups {
        if !classes.contains(&group.class) {
            classes.push(group.class);
        }
    }

    let mut text = "import XCTest\n\n".to_string();
    for (index, class) in classes.iter().enumerate() {
        let base = class
            .strip_suffix("Tests")
            .map(|name| format!("{name}Harness"))
            .ok_or_else(|| format!("{class} must end with Tests to derive its harness"))?;
        if index > 0 {
            text.push('\n');
        }
        text.push_str(&format!("final class {class}: {base} {{\n"));
        let mut last_arm: Option<&str> = None;
        let mut last_was_aggregate = false;
        for group in groups.iter().filter(|group| group.class == *class) {
            let (call, arm, is_aggregate) = method_call(group)?;
            if !is_aggregate && last_was_aggregate {
                text.push('\n');
            }
            if !is_aggregate
                && !last_was_aggregate
                && last_arm.is_some_and(|previous| previous != arm)
            {
                text.push('\n');
            }
            text.push_str(&format!(
                "    func {}() throws {{\n        {call}\n    }}\n",
                group.method
            ));
            last_arm = Some(arm);
            last_was_aggregate = is_aggregate;
        }
        text.push_str("}\n");
    }
    Ok(text)
}

fn method_call<'a>(group: &Group<'a>) -> Result<(String, &'a str, bool), String> {
    let journey_total = group.rows.iter().find(|row| row.arm == "total");
    if let Some(total) = journey_total {
        if group.rows.iter().filter(|row| row.arm == "total").count() != 1 {
            return Err(format!("duplicate journey total row for {}", group.method));
        }
        let mut arms = BTreeSet::new();
        for row in &group.rows {
            if row.fixture != total.fixture {
                return Err(format!(
                    "journey rows for {} mix fixtures {} and {}",
                    group.method, total.fixture, row.fixture
                ));
            }
            if row.arm != "total" && row.gated {
                return Err(format!(
                    "journey segment row {} ({}) must be a reference row, not gated",
                    group.method, row.arm
                ));
            }
            if !arms.insert(row.arm.as_str()) {
                return Err(format!("duplicate {} row for {}", row.arm, group.method));
            }
        }
        return Ok((
            format!(
                "try measureJourney(fixture: \"{}\")",
                escape(&total.fixture)
            ),
            "total",
            false,
        ));
    }
    if group.class == "JourneySegmentsPerformanceTests"
        && group.rows.len() > 1
        && group.rows[0].fixture != "aggregate"
        && group.rows.iter().all(|row| !row.gated)
    {
        let fixture = &group.rows[0].fixture;
        let mut arms = BTreeSet::new();
        for row in &group.rows {
            if row.fixture != *fixture {
                return Err(format!(
                    "journey rows for {} mix fixtures {} and {}",
                    group.method, fixture, row.fixture
                ));
            }
            if !arms.insert(row.arm.as_str()) {
                return Err(format!("duplicate {} row for {}", row.arm, group.method));
            }
        }
        return Ok((
            format!("try measureJourney(fixture: \"{}\")", escape(fixture)),
            "total",
            false,
        ));
    }
    if group.rows.len() != 1 {
        return Err(format!("duplicate test method {}", group.method));
    }
    let row = group.rows[0];
    let is_aggregate = row.fixture == "aggregate";
    let case = enum_case(&row.arm)?;
    let call = if is_aggregate {
        format!("try measure(.{case})")
    } else {
        format!(
            "try measure(.{case}, fixture: \"{}\")",
            escape(&row.fixture)
        )
    };
    Ok((call, &row.arm, is_aggregate))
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

fn enum_case(arm: &str) -> Result<&str, String> {
    let value = arm.strip_prefix("reader.").unwrap_or(arm);
    validate_identifier(value, "arm")?;
    Ok(value)
}

fn validate_identifier(value: &str, kind: &str) -> Result<(), String> {
    if !value.is_empty()
        && value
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
            schema: 2,
            benchmark: "stage".to_string(),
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
        let text = source(&rows, "benchmarks/native/stage-rows.json", None).unwrap();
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
    fn emits_the_swift_case_for_a_reader_prefixed_arm() {
        let rows = manifest(vec![row(
            "StagePerformanceTests/testExtract()",
            "reader.extract",
            "long-article-480",
        )]);
        let text = source(&rows, "manifest.json", None).unwrap();
        assert!(text.contains(
            "func testExtract() throws {\n        try measure(.extract, fixture: \"long-article-480\")"
        ));
    }

    #[test]
    fn rejects_a_duplicate_method() {
        let rows = manifest(vec![
            row("StagePerformanceTests/testOne()", "extract", "aggregate"),
            row("StagePerformanceTests/testOne()", "plan", "aggregate"),
        ]);
        assert!(
            source(&rows, "manifest.json", None)
                .unwrap_err()
                .contains("duplicate")
        );
    }

    #[test]
    fn emits_a_journey_class_from_total_and_segment_rows() {
        let total = row(
            "JourneyPerformanceTests/testJourney027Hn()",
            "total",
            "027-hn",
        );
        let segment = row(
            "JourneyPerformanceTests/testJourney027Hn()",
            "extract",
            "027-hn",
        );
        let rows = manifest(vec![total, segment]);
        let text = source(&rows, "manifest.json", None).unwrap();
        assert!(text.contains("final class JourneyPerformanceTests: JourneyPerformanceHarness"));
        assert_eq!(text.matches("func testJourney027Hn()").count(), 1);
        assert!(text.contains("try measureJourney(fixture: \"027-hn\")"));
    }

    #[test]
    fn emits_a_journey_segments_class_without_a_total_row() {
        let rows = manifest(vec![
            row(
                "JourneySegmentsPerformanceTests/testJourneyLongArticle480()",
                "extract",
                "long-article-480",
            ),
            row(
                "JourneySegmentsPerformanceTests/testJourneyLongArticle480()",
                "plan",
                "long-article-480",
            ),
        ]);
        let text = source(&rows, "manifest.json", None).unwrap();
        assert!(text.contains(
            "final class JourneySegmentsPerformanceTests: JourneySegmentsPerformanceHarness"
        ));
        assert_eq!(text.matches("func testJourneyLongArticle480()").count(), 1);
        assert!(text.contains("try measureJourney(fixture: \"long-article-480\")"));
    }

    #[test]
    fn rejects_duplicate_rows_outside_the_journey_segments_class() {
        let rows = manifest(vec![
            row(
                "InteractionPerformanceTests/testScrubPerformance()",
                "scrub",
                "pipeline",
            ),
            row(
                "InteractionPerformanceTests/testScrubPerformance()",
                "scrubHitch",
                "pipeline",
            ),
        ]);
        let error = source(&rows, "manifest.json", None).unwrap_err();
        assert!(error.contains("duplicate test method"), "{error}");
    }

    #[test]
    fn accepts_an_ungated_journey_total_and_rejects_a_gated_segment() {
        let total = row(
            "JourneyPerformanceTests/testJourney027Hn()",
            "total",
            "027-hn",
        );
        assert!(source(&manifest(vec![total]), "manifest.json", None).is_ok());

        let mut total = row(
            "JourneyPerformanceTests/testJourney027Hn()",
            "total",
            "027-hn",
        );
        total.gated = false;
        let mut segment = row(
            "JourneyPerformanceTests/testJourney027Hn()",
            "extract",
            "027-hn",
        );
        segment.gated = true;
        assert!(
            source(&manifest(vec![total, segment]), "manifest.json", None)
                .unwrap_err()
                .contains("reference row")
        );
    }

    #[test]
    fn filters_to_requested_classes() {
        let rows = manifest(vec![
            row(
                "StagePerformanceTests/testAggregateExtract()",
                "extract",
                "aggregate",
            ),
            row(
                "EntryOpenPerformanceTests/testEntryOpenPerformance()",
                "reader.open.active",
                "long-article-480",
            ),
        ]);
        let selected = vec!["StagePerformanceTests".to_string()];
        let text = source(&rows, "manifest.json", Some(&selected)).unwrap();
        assert!(text.contains("final class StagePerformanceTests: StagePerformanceHarness"));
        assert!(!text.contains("EntryOpenPerformanceTests"));
    }
}
