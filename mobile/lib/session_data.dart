import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'connection.dart';

List<Json> jsonRows(Object? value) =>
    value is List ? value.whereType<Json>().toList() : [];

String localDate(String raw) {
  final date = DateTime.tryParse(raw)?.toLocal();
  if (date == null) return '';
  return '${date.month}/${date.day} ${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}';
}

String activityTime(Object? raw, DateTime now) {
  final date = raw is String ? DateTime.tryParse(raw)?.toLocal() : null;
  if (date == null) return '';
  final age = now.difference(date);
  if (age.inSeconds < 60) return 'Now';
  if (age.inHours < 1) return '${age.inMinutes}m';
  if (age.inHours < 24) return '${age.inHours}h';
  if (age.inDays < 7) return '${age.inDays}d';
  return '${date.month}/${date.day}';
}

enum FollowUpState { idle, sending, accepted, unconfirmed }

class SessionDrafts extends ChangeNotifier {
  final _drafts = <(String, String), SessionDraft>{};

  (String, String) _key(Json session) =>
      (session['accountID'] as String, session['reference'] as String);

  SessionDraft forSession(Json session) => _drafts.putIfAbsent(
    _key(session),
    () => SessionDraft()..addListener(notifyListeners),
  );

  SessionDraft? lookup(Json session) => _drafts[_key(session)];

  @override
  void dispose() {
    for (final draft in _drafts.values) {
      draft.removeListener(notifyListeners);
    }
    _drafts.clear();
    super.dispose();
  }
}

class SessionDraft extends ChangeNotifier {
  String _text = '';
  String get text => _text;
  String? feedback;
  FollowUpState state = FollowUpState.idle;

  void edit(String value) {
    if (value == _text) return;
    _text = value;
    if (state == FollowUpState.accepted || state == FollowUpState.idle) {
      state = FollowUpState.idle;
      feedback = null;
    }
    notifyListeners();
  }

  Future<void> send(
    StudioConnection studio,
    Json session, {
    bool confirmRetry = false,
  }) async {
    final message = text;
    if (state == FollowUpState.sending ||
        (state == FollowUpState.unconfirmed && !confirmRetry) ||
        message.trim().isEmpty) {
      return;
    }
    if (utf8.encode(message).length >= 32 * 1024) {
      feedback = 'Enter a follow-up under 32 KB.';
      notifyListeners();
      return;
    }
    state = FollowUpState.sending;
    feedback = 'Sending follow-up…';
    notifyListeners();
    try {
      await studio.reply(session, message);
      if (text == message) _text = '';
      state = FollowUpState.accepted;
      feedback = 'Follow-up accepted by the host.';
    } catch (issue) {
      state = FollowUpState.unconfirmed;
      feedback = issue.toString();
    }
    notifyListeners();
  }
}

List<Json> matchingSessions(
  Iterable<Json> sessions,
  Map<String, Json> accounts, {
  required String query,
  String? accountID,
  String? project,
}) {
  final words = query.trim().toLowerCase().split(RegExp(r'\s+'));
  return sessions.where((session) {
    final id = session['accountID'];
    if (accountID != null && id != accountID) return false;
    if (project != null && session['project'] != project) return false;
    final account = accounts[id];
    final searchable = [
      session['title'],
      session['project'],
      account?['name'],
      account?['provider'],
    ].whereType<String>().join(' ').toLowerCase();
    return words.every(searchable.contains);
  }).toList();
}
