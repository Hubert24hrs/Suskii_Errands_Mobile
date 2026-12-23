import 'package:suskii_domain/suskii_domain.dart';

/// The messages of one chat as far back as they have been read, newest first.
///
/// The newest page is read again on every change and the ones before it only
/// when somebody scrolls that far. Each new message pushes an old one off the
/// newest page, so what was read stays here and that page is laid over it.
class MeetMessageLog {
  List<MeetMessage> _messages = const <MeetMessage>[];
  bool _whole = false;

  List<MeetMessage> get messages => _messages;

  /// Whether it reaches back to the first message of the chat.
  bool get whole => _whole;

  int? get oldestId => _messages.isEmpty ? null : _messages.last.id;

  /// The newest page, as the server has it now.
  void live(List<MeetMessage> page) {
    if (page.length < kMeetMessagePage) {
      _messages = page;
      _whole = true;
      return;
    }
    final from = page.last.id;
    // Nothing of what was read is on the page: more came than it holds, and
    // whatever lies between was never read. It starts again from here.
    final missed = _messages.isNotEmpty && _messages.first.id < from;
    if (_messages.isEmpty || missed) {
      _messages = page;
      _whole = false;
      return;
    }
    _messages = <MeetMessage>[
      ...page,
      for (final m in _messages)
        if (m.id < from) m,
    ];
  }

  /// The page before the message [beforeId]. One that was asked for before
  /// the log started again belongs nowhere in it.
  void older(List<MeetMessage> page, {required int beforeId}) {
    if (beforeId != oldestId) return;
    _messages = <MeetMessage>[..._messages, ...page];
    _whole = page.length < kMeetMessagePage;
  }

  /// A message of it that changed here: only the newest page is read again.
  void replace(MeetMessage message) => _messages = <MeetMessage>[
    for (final m in _messages) m.id == message.id ? message : m,
  ];
}
