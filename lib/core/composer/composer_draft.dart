/// The composer's draft model: staged attachments as sentinel characters in
/// the text, and the registry that gives each sentinel its meaning.
///
/// A chat composer is not a plain string — a draft can hold files, pictures
/// and folders *between* the words, in the order they were dropped or pasted.
/// The model here is the same one WeChat's and Telegram's desktop clients
/// use: the text is the single source of truth, and every attachment is one
/// character in it. Deleting the character deletes the attachment; there is
/// no second list to fall out of step.
///
/// The character is a **private-use code point**, not the bare
/// `U+FFFC OBJECT REPLACEMENT CHARACTER` a document format would use: every
/// attachment needs its own identity so that inserting a second file *before*
/// the first does not swap their meanings. `U+E000` upwards gives 6,400
/// distinct sentinels — one per concurrently staged attachment, which is
/// orders of magnitude past anything a person stages by hand.
library;

/// What a staged attachment is, as far as the draft is concerned.
///
/// A closed set rather than a flag per kind: the send path dispatches on it,
/// and a kind added later — a voice note, say — is one more value here and
/// one more branch there, not a new boolean nobody remembers to check.
enum StagedAttachmentKind {
  /// An ordinary file, sent as a file Transfer.
  file,

  /// A picture, sent as an image Transfer and previewed as a thumbnail.
  image,

  /// A whole directory, sent as one folder Transfer.
  folder,
}

/// A file, picture or folder chosen for the next message but not sent yet.
///
/// The draft's own small model: it knows what to call the thing, what kind of
/// thing it is and how big it is, and nothing else — the conversation owns
/// the sending.
final class StagedAttachment {
  /// Stages [path], which will be sent as [name].
  StagedAttachment({
    required this.path,
    required this.name,
    required this.kind,
    this.appOwned = false,
    this.sizeBytes,
  });

  /// Where the bytes are, as the engine will read them — or, for a folder,
  /// the directory they are read from at send time.
  final String path;

  /// What the chip says it is — a file chip's label, a thumbnail's tooltip.
  final String name;

  /// What the far side will do with it.
  final StagedAttachmentKind kind;

  /// Whether this is a temporary file the application itself created.
  ///
  /// True only for a picture pasted out of the clipboard, which this app
  /// wrote into the temporary directory. Such a file can be taken away
  /// again when it is un-staged or the composer goes away; a file a person
  /// picked or dropped is theirs and is never marked this way.
  final bool appOwned;

  /// The file's length in bytes, read once when it was staged — what the
  /// chip shows beside the name. Null for a folder, whose size is not one
  /// number, and for a file that could not be measured.
  final int? sizeBytes;

  /// Whether the draft has already let this attachment go into a message —
  /// sent, or queued for a peer that is not reachable.
  ///
  /// From that moment the message record owns the file: an app-owned paste's
  /// temporary file is deleted with the *message* (see
  /// `LocalTransferController.deleteMessage`), not with the draft, and
  /// deleting it here would break a queued resend and the sent bubble's own
  /// copy. Releasing a consumed attachment from the draft is therefore
  /// silent — only an attachment the user actually took back out gets its
  /// temp file deleted.
  bool consumed = false;

  /// Whether the far side will draw it as a picture.
  bool get isImage => kind == StagedAttachmentKind.image;

  /// Whether this stages a whole directory rather than one file.
  ///
  /// A folder is one attachment and one Transfer: its files are enumerated
  /// when 发送 is pressed, so what the chip shows is what was picked, not a
  /// snapshot of what was inside it at that moment.
  bool get isFolder => kind == StagedAttachmentKind.folder;
}

/// The first private-use code point a sentinel may be.
const int _sentinelBase = 0xE000;

/// How many distinct sentinels the private-use block holds: `U+E000` through
/// `U+F8FF`, inclusive.
const int _sentinelSlots = 0xF8FF - _sentinelBase + 1;

/// The object-replacement character `U+FFFC`, treated as a sentinel too.
///
/// Nothing this app writes produces it — sentinels are private-use — but a
/// draft can meet one arriving from outside (a rich-text copy from another
/// application), and it must not be mistaken for ordinary text. Public so the
/// controller's reconciliation can strip it wherever it appears, including on
/// paths that never pass through [stripComposerObjectChars] — a mobile IME's
/// own paste writes straight into the text.
const int composerObjectReplacementChar = 0xFFFC;

/// The registry slot [codeUnit] names, or null when it is not a sentinel.
int? composerSentinelSlot(int codeUnit) {
  if (codeUnit < _sentinelBase ||
      codeUnit > _sentinelBase + _sentinelSlots - 1) {
    return null;
  }
  return codeUnit - _sentinelBase;
}

/// The character that stands for registry slot [slot] in the draft text.
int composerSentinelCodeUnit(int slot) {
  assert(slot >= 0 && slot < _sentinelSlots, 'a sentinel slot is in range');
  return _sentinelBase + slot;
}

/// Whether [codeUnit] is a character the composer must never carry as text:
/// a sentinel of ours or the foreign object-replacement character.
bool _isComposerObjectChar(int codeUnit) =>
    composerSentinelSlot(codeUnit) != null ||
    codeUnit == composerObjectReplacementChar;

/// [text] with every composer object character removed.
///
/// Applied to text that arrives from *outside* the draft — a clipboard paste,
/// an IME commit — so a sentinel copied out of one composer cannot be pasted
/// into another and resolve against the wrong registry. Never applied to the
/// draft's own text: there the characters are the attachments.
String stripComposerObjectChars(String text) {
  if (text.isEmpty) return text;
  final buffer = StringBuffer();
  var changed = false;
  for (var i = 0; i < text.length; i++) {
    final codeUnit = text.codeUnitAt(i);
    if (_isComposerObjectChar(codeUnit)) {
      changed = true;
      continue;
    }
    buffer.writeCharCode(codeUnit);
  }
  return changed ? buffer.toString() : text;
}

/// The registry that gives each sentinel its [StagedAttachment].
///
/// Slots are append-only identities: staging takes a free slot or the next
/// fresh one, and a slot is only reused after its sentinel has left the text.
/// That is what keeps "the second file dropped before the first" honest —
/// each sentinel still names the attachment it was born with.
final class ComposerAttachmentBook {
  final Map<int, StagedAttachment> _attachments = {};
  final List<int> _freeSlots = <int>[];
  int _nextSlot = 0;

  /// How many attachments are currently referenced by the draft.
  int get liveCount => _attachments.length;

  /// Whether no attachment is staged at all.
  bool get isEmpty => _attachments.isEmpty;

  /// Whether at least one attachment is staged.
  bool get isNotEmpty => _attachments.isNotEmpty;

  /// The attachment [slot] names, or null when the slot is not live.
  StagedAttachment? operator [](int slot) => _attachments[slot];

  /// Whether [slot] names a live attachment.
  bool contains(int slot) => _attachments.containsKey(slot);

  /// Registers [attachment] and answers the sentinel slot it lives at, or
  /// null when every slot is taken — a state no real draft reaches.
  int? stage(StagedAttachment attachment) {
    if (_attachments.length >= _sentinelSlots) return null;
    final int slot;
    if (_freeSlots.isNotEmpty) {
      slot = _freeSlots.removeLast();
    } else {
      slot = _nextSlot++;
    }
    _attachments[slot] = attachment;
    return slot;
  }

  /// Releases every slot not in [referenced], answering what was released —
  /// the attachments whose sentinels the text no longer carries, in whatever
  /// order the map yields them.
  List<StagedAttachment> releaseUnreferenced(Set<int> referenced) {
    final released = <StagedAttachment>[];
    _attachments.removeWhere((slot, attachment) {
      if (referenced.contains(slot)) return false;
      _freeSlots.add(slot);
      released.add(attachment);
      return true;
    });
    return released;
  }

  /// Releases everything, answering all of it — what disposing the composer
  /// or clearing the draft does with whatever is still staged.
  List<StagedAttachment> clear() {
    final released = _attachments.values.toList(growable: false);
    _attachments.clear();
    _freeSlots.clear();
    _nextSlot = 0;
    return released;
  }
}

/// One piece of a parsed draft: a run of plain text, or one attachment
/// sentinel. [start] and [end] are offsets into the draft text in UTF-16 code
/// units — the same units a `TextEditingValue` selection counts in.
final class ComposerDraftSegment {
  const ComposerDraftSegment._(this.start, this.end, this.attachmentSlot);

  /// A run of ordinary text between [start] and [end).
  const ComposerDraftSegment.text(int start, int end)
    : this._(start, end, null);

  /// The attachment sentinel occupying [start] (a single code unit; [end] is
  /// [start] + 1).
  const ComposerDraftSegment.attachment(int start, int slot)
    : this._(start, start + 1, slot);

  /// Where the segment starts in the draft text.
  final int start;

  /// Where it ends — exclusive.
  final int end;

  /// The registry slot this segment's sentinel names, or null for text.
  final int? attachmentSlot;

  /// Whether this segment is an attachment rather than text.
  bool get isAttachment => attachmentSlot != null;
}

/// The draft text as an ordered list of text runs and attachment sentinels.
///
/// The order *is* the answer to "what gets sent first": a file dropped before
/// a sentence and another dropped after it parse to file, text, file — and
/// the send path walks the list rather than grouping by kind. Empty text runs
/// are not emitted, so two attachments dropped back to back are two adjacent
/// segments rather than an empty message between them.
List<ComposerDraftSegment> parseComposerDraft(String text) {
  final segments = <ComposerDraftSegment>[];
  var runStart = 0;
  for (var i = 0; i < text.length; i++) {
    final slot = composerSentinelSlot(text.codeUnitAt(i));
    if (slot == null) continue;
    if (i > runStart) {
      segments.add(ComposerDraftSegment.text(runStart, i));
    }
    segments.add(ComposerDraftSegment.attachment(i, slot));
    runStart = i + 1;
  }
  if (runStart < text.length) {
    segments.add(ComposerDraftSegment.text(runStart, text.length));
  }
  return segments;
}
