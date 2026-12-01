// ignore_for_file: invalid_annotation_target

import 'package:freezed_annotation/freezed_annotation.dart';

import 'discovery.dart';

part 'icebreaker.freezed.dart';
part 'icebreaker.g.dart';

/// Icebreaker games. Games never take stakes (§8.9); in M1 they cost nothing.
@freezed
abstract class MeetGame with _$MeetGame {
  @JsonSerializable(fieldRename: FieldRename.snake)
  const factory MeetGame({
    required String key,
    required bool available,

    /// `card_required` or `daily_limit` when not [available].
    String? lockedReason,
    @Default(0) int freeRoundsLeft,
    @Default(0) int cost,
  }) = _MeetGame;

  factory MeetGame.fromJson(Map<String, dynamic> json) =>
      _$MeetGameFromJson(json);
}

enum GameRoundState {
  @JsonValue('waiting')
  waiting,

  /// Both answered: the answers flip.
  @JsonValue('revealed')
  revealed,
  @JsonValue('expired')
  expired,
}

@freezed
abstract class GameRoundStart with _$GameRoundStart {
  @JsonSerializable(fieldRename: FieldRename.snake)
  const factory GameRoundStart({
    required String roundId,
    required String gameKey,
    required String prompt,

    /// Null for a free-text prompt (truth or dare).
    List<String>? options,
    int? messageId,
  }) = _GameRoundStart;

  factory GameRoundStart.fromJson(Map<String, dynamic> json) =>
      _$GameRoundStartFromJson(json);
}

/// One answer, once revealed. When [withheld], the other person's free text
/// is waiting for a person: show "answered" and no text.
@freezed
abstract class GameAnswer with _$GameAnswer {
  @JsonSerializable(fieldRename: FieldRename.snake)
  const factory GameAnswer({
    @Default(false) bool fromMe,
    int? choice,
    String? label,
    String? text,
    @Default(false) bool withheld,
  }) = _GameAnswer;

  factory GameAnswer.fromJson(Map<String, dynamic> json) =>
      _$GameAnswerFromJson(json);
}

@freezed
abstract class GameRound with _$GameRound {
  @JsonSerializable(fieldRename: FieldRename.snake)
  const factory GameRound({
    required String roundId,
    required String conversationId,
    required String gameKey,
    required String prompt,
    List<String>? options,
    required GameRoundState state,
    DateTime? expiresAt,
    @Default(false) bool startedByMe,
    GameAnswer? myAnswer,

    /// The other person answered; never what.
    @Default(false) bool peerAnswered,

    /// Null until both have answered.
    List<GameAnswer>? answers,
  }) = _GameRound;

  const GameRound._();

  factory GameRound.fromJson(Map<String, dynamic> json) =>
      _$GameRoundFromJson(json);

  bool get freeText => options == null;

  /// Both picked the same option (the result chip's "in common").
  bool get sameChoice {
    final a = answers;
    if (a == null || a.length < 2) return false;
    return a[0].choice != null && a[0].choice == a[1].choice;
  }
}

/// What a game answer is: an option index, or free text (1-150 characters,
/// screened like any profile text).
@immutable
class GameAnswerInput {
  const GameAnswerInput.choice(int this.choice) : text = null;
  const GameAnswerInput.text(String this.text) : choice = null;

  final int? choice;
  final String? text;

  Map<String, Object> toWire() => choice != null
      ? <String, Object>{'choice': choice!}
      : <String, Object>{'text': text!};
}

@freezed
abstract class GameAnswerResult with _$GameAnswerResult {
  const factory GameAnswerResult({
    required GameRoundState state,
    List<GameAnswer>? answers,
  }) = _GameAnswerResult;

  factory GameAnswerResult.fromJson(Map<String, dynamic> json) =>
      _$GameAnswerResultFromJson(json);
}

@freezed
abstract class DailyQuestionAnswer with _$DailyQuestionAnswer {
  const factory DailyQuestionAnswer({required int choice, String? label}) =
      _DailyQuestionAnswer;

  factory DailyQuestionAnswer.fromJson(Map<String, dynamic> json) =>
      _$DailyQuestionAnswerFromJson(json);
}

@freezed
abstract class MatchDailyAnswer with _$MatchDailyAnswer {
  const factory MatchDailyAnswer({
    required MeetCardLite profile,
    required int choice,
    String? label,
  }) = _MatchDailyAnswer;

  factory MatchDailyAnswer.fromJson(Map<String, dynamic> json) =>
      _$MatchDailyAnswerFromJson(json);
}

/// Today's question. Matches' answers stay hidden until the caller answers;
/// each person answers once.
@freezed
abstract class DailyQuestion with _$DailyQuestion {
  @JsonSerializable(fieldRename: FieldRename.snake)
  const factory DailyQuestion({
    String? day,
    required String prompt,
    @Default(<String>[]) List<String> options,
    DailyQuestionAnswer? myAnswer,
    @Default(<MatchDailyAnswer>[]) List<MatchDailyAnswer> matchAnswers,
  }) = _DailyQuestion;

  factory DailyQuestion.fromJson(Map<String, dynamic> json) =>
      _$DailyQuestionFromJson(json);
}
