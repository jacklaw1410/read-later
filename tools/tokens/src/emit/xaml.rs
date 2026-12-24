use crate::model::{ColorRef, Doc};
use crate::naming::{hex_bare, pascal};
use crate::validate::resolve_color;

pub fn emit(doc: &Doc) -> Result<String, String> {
    let mut lines: Vec<String> = vec![
        "<ResourceDictionary".to_string(),
        "    xmlns=\"http://schemas.microsoft.com/winfx/2006/xaml/presentation\"".to_string(),
        "    xmlns:x=\"http://schemas.microsoft.com/winfx/2006/xaml\">".to_string(),
        "    <ResourceDictionary.ThemeDictionaries>".to_string(),
        "        <ResourceDictionary x:Key=\"Light\">".to_string(),
    ];
    for (role, entry) in &doc.semantic.color {
        lines.push(colour(doc, role, &entry.light)?);
    }
    lines.push("        </ResourceDictionary>".to_string());
    lines.push("        <ResourceDictionary x:Key=\"Dark\">".to_string());
    for (role, entry) in &doc.semantic.color {
        lines.push(colour(doc, role, &entry.dark)?);
    }
    lines.push("        </ResourceDictionary>".to_string());
    lines.push("    </ResourceDictionary.ThemeDictionaries>".to_string());

    for (role, spec) in &doc.semantic.space {
        lines.push(format!(
            "    <x:Double x:Key=\"Space{}\">{}</x:Double>",
            pascal(role),
            spec.value
        ));
    }
    for (role, spec) in &doc.semantic.radius {
        lines.push(format!(
            "    <x:Double x:Key=\"Radius{}\">{}</x:Double>",
            pascal(role),
            spec.value
        ));
    }
    for (role, spec) in &doc.semantic.size {
        lines.push(format!(
            "    <x:Double x:Key=\"Size{}\">{}</x:Double>",
            pascal(role),
            spec.value
        ));
    }
    for (role, spec) in &doc.semantic.typography {
        lines.push(format!(
            "    <x:Double x:Key=\"Type{}Size\">{}</x:Double>",
            pascal(role),
            spec.size
        ));
        if let Some(line) = spec.line {
            lines.push(format!(
                "    <x:Double x:Key=\"Type{}Line\">{line}</x:Double>",
                pascal(role)
            ));
        }
        if let Some(tracking) = spec.tracking {
            // WinUI counts tracking in 1/1000 em.
            let per_mille = (tracking * 1000.0).round() as i32;
            lines.push(format!(
                "    <x:Int32 x:Key=\"Type{}Tracking\">{per_mille}</x:Int32>",
                pascal(role)
            ));
        }
    }
    for (role, spec) in &doc.semantic.motion {
        lines.push(format!(
            "    <x:Int32 x:Key=\"Motion{}\">{}</x:Int32>",
            pascal(role),
            spec.duration
        ));
        // KeySpline is not a resource type, so WinUI gets the four numbers and
        // builds the spline where it animates.
        if let Some([x1, y1, x2, y2]) = spec.curve.cubic() {
            let key = pascal(role);
            for (axis, value) in [("X1", x1), ("Y1", y1), ("X2", x2), ("Y2", y2)] {
                lines.push(format!(
                    "    <x:Double x:Key=\"Motion{key}Ease{axis}\">{}</x:Double>",
                    trim_float(value)
                ));
            }
        }
    }
    lines.push("</ResourceDictionary>".to_string());

    Ok(lines.join("\n") + "\n")
}

fn trim_float(value: f64) -> String {
    let text = format!("{value}");
    if text.contains('.') {
        text.trim_end_matches('0').trim_end_matches('.').to_string()
    } else {
        text
    }
}

fn colour(doc: &Doc, role: &str, value: &ColorRef) -> Result<String, String> {
    let key = pascal(role);
    let Some(alpha) = value.alpha() else {
        return Ok(format!(
            "                <Color x:Key=\"{key}\">{}</Color>",
            resolve_color(doc, value)?
        ));
    };
    // XAML spells alpha first, as #AARRGGBB.
    Ok(format!(
        "                <Color x:Key=\"{key}\">#{:02X}{}</Color>",
        (alpha * 255.0) as u32,
        hex_bare(resolve_color(doc, value)?)
    ))
}
