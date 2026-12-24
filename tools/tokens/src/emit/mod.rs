use crate::model::Doc;

pub mod css;
pub mod kotlin;
pub mod specimen;
pub mod swift;
pub mod xaml;

pub struct Output {
    pub path: &'static str,
    pub text: String,
}

pub fn emit_all(doc: &Doc) -> Result<Vec<Output>, String> {
    Ok(vec![
        Output {
            path: "packages/ReadLaterUI/Sources/ReadLaterUI/Generated/ThemeTokens.swift",
            text: swift::emit(doc)?,
        },
        Output {
            path: "design/generated/tokens.css",
            text: css::emit(doc)?,
        },
        Output {
            path: "design/generated/Tokens.kt",
            text: kotlin::emit(doc)?,
        },
        Output {
            path: "design/generated/Tokens.xaml",
            text: xaml::emit(doc)?,
        },
        Output {
            path: "design/specimen/specimen.html",
            text: specimen::emit_specimen(doc)?,
        },
        Output {
            path: "design/specimen/index.html",
            text: specimen::emit_index(doc)?,
        },
    ])
}
