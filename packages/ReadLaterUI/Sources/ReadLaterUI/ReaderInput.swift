import ReadLaterCore

/// One block's reader inputs. `washCursor` is the block-local wash position;
/// a block never reads the document-wide wash index.
public struct ReaderBlockInput: Identifiable {
    public let block: Block
    public let slots: [WordSlot]
    public let footnote: FootnoteAttachment?
    public let washCursor: BlockWashState

    public var id: Int { block.id }

    public init(
        block: Block,
        slots: [WordSlot],
        footnote: FootnoteAttachment?,
        washCursor: BlockWashState
    ) {
        self.block = block
        self.slots = slots
        self.footnote = footnote
        self.washCursor = washCursor
    }
}

/// The pure Reader input value. It carries article-wide data and one input
/// per rendered block. The document-wide wash model stays outside this value;
/// each block receives only its own cursor.
public struct ReaderInput {
    public let document: Document
    public let blockRoles: BlockRoles
    public let spoken: SpokenWordNumbering
    public let blocks: [ReaderBlockInput]

    @MainActor
    public init(
        document: Document,
        blockRoles: BlockRoles,
        spoken: SpokenWordNumbering,
        washCursor: @MainActor (Int) -> BlockWashState
    ) {
        self.document = document
        self.blockRoles = blockRoles
        self.spoken = spoken
        self.blocks = blockRoles.readableBlocks.map { block in
            ReaderBlockInput(
                block: block,
                slots: spoken.byBlock[block.id] ?? [],
                footnote: blockRoles.footnotes[block.id],
                washCursor: washCursor(block.id)
            )
        }
    }
}
