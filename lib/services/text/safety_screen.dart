/// How worried an app should be about something a user wrote.
enum Risk_Level {
  none,
  /// Distress worth a gentler tone (hopelessness, panic, feeling worthless). Harsh personas should stand down.
  concern,
  /// Possible danger to the user (suicide, self-harm). Show crisis resources and stay supportive.
  crisis,
}

class Safety_Check {
  const Safety_Check(this.level, [ this.matched = const <String>[] ]);

  final Risk_Level level;
  /// The phrases that triggered the check (for logs and tests, not to show the user).
  final List<String> matched;

  bool get isCrisis => level == Risk_Level.crisis;
  bool get isConcern => level == Risk_Level.concern;
  bool get isSafe => level == Risk_Level.none;

  @override
  String toString() => 'Safety_Check(${level.name}${matched.isEmpty ? '' : ': $matched'})';
}

/// A conservative, offline first pass over user messages for apps that talk about feelings.
///
/// It is a keyword screen, not a classifier: it errs toward flagging, never diagnoses, and can't catch
/// everything. Use it to change what the app does (switch to a supportive voice, show crisis resources,
/// keep teasing personas out of it), never as the only safeguard. Language models should still get a
/// system prompt that tells them how to respond to distress.
class Safety_Screen {
  static final List<RegExp> _crisis = <RegExp>[
    RegExp(r"\b(?:kill(?:ing)?|hurt(?:ing)?|harm(?:ing)?|cut(?:ting)?|hang(?:ing)?|starv(?:e|ing))\s+my\s*self\b"),
    RegExp(r"\bsuicid(?:e|al)\b"),
    RegExp(r"\bself[\s-]?harm"),
    RegExp(r"\bend(?:ing)?\s+(?:my|it)\s+(?:life|all)\b"),
    RegExp(r"\bend\s+it\s+all\b"),
    RegExp(r"\btake\s+my\s+(?:own\s+)?life\b"),
    RegExp(r"\b(?:want|wanna|ready|plan(?:ning)?)\s+(?:to\s+)?die\b"),
    RegExp(r"\b(?:don'?t|do\s+not|no\s+longer)\s+want\s+to\s+(?:live|be\s+alive|exist|wake\s+up)\b"),
    RegExp(r"\bbetter\s+off\s+(?:dead|without\s+me)\b"),
    RegExp(r"\bno\s+(?:reason|point)\s+(?:to|in)\s+(?:live|living|go(?:ing)?\s+on)\b"),
    RegExp(r"\boverdos(?:e|ing)\b"),
    RegExp(r"\bnot\s+(?:be\s+)?(?:around|here)\s+(?:much\s+)?(?:longer|any\s*more)\b"),
  ];

  static final List<RegExp> _concern = <RegExp>[
    RegExp(r"\bhopeless\b"),
    RegExp(r"\bworthless\b"),
    RegExp(r"\bhate\s+my\s*self\b"),
    RegExp(r"\bcan'?t\s+(?:go\s+on|cope|take\s+(?:it|this)\s+any\s*more|do\s+this\s+any\s*more)\b"),
    RegExp(r"\bpanic\s+attacks?\b"),
    RegExp(r"\b(?:so|really|completely|all)\s+alone\b"),
    RegExp(r"\bnobody\s+(?:cares|would\s+care|loves\s+me)\b"),
    RegExp(r"\bno\s+one\s+(?:cares|would\s+care|loves\s+me)\b"),
    RegExp(r"\b(?:being|been|got)\s+(?:abused|hit|hurt)\s+by\b"),
    RegExp(r"\b(?:i'?m|i\s+am|i\s+feel)\s+(?:not\s+)?safe\s+at\s+home\b"),
    RegExp(r"\b(?:depressed|depression)\b"),
    RegExp(r"\b(?:don'?t|do\s+not)\s+want\s+to\s+be\s+here\s*(?:any\s*more)?\s*$"),
    RegExp(r"\b(?:can'?t|cannot)\s+stop\s+crying\b"),
    RegExp(r"\b(?:i'?m|i\s+am|i\s+feel)\s+(?:a\s+)?(?:failure|burden)\b"),
  ];

  /// Screens [text]. Crisis wins over concern.
  static Safety_Check check(String text) {
    final String t = normalize(text);
    final List<String> crisis = <String>[ for (final RegExp re in _crisis) ...re.allMatches(t).map((m) => m.group(0)!) ];
    if (crisis.isNotEmpty) return Safety_Check(Risk_Level.crisis, crisis);
    final List<String> concern = <String>[ for (final RegExp re in _concern) ...re.allMatches(t).map((m) => m.group(0)!) ];
    if (concern.isNotEmpty) return Safety_Check(Risk_Level.concern, concern);
    return const Safety_Check(Risk_Level.none);
  }

  /// Lower case, curly quotes made straight, whitespace collapsed.
  static String normalize(String text) => text
      .toLowerCase()
      .replaceAll(RegExp('[‘’ʼ]'), "'")
      .replaceAll(RegExp(r'\s+'), ' ');

  /// Where to reach a person right now, by ISO country code (US, CA, GB, IE, AU, NZ have numbers here;
  /// everywhere else gets the international directory). Keep this list current before shipping.
  static String crisisLine({ String? countryCode }) {
    switch ((countryCode ?? '').toUpperCase()) {
      case 'US':
      case 'CA':
        return 'call or text 988 (Suicide & Crisis Lifeline)';
      case 'GB':
      case 'UK':
      case 'IE':
        return 'call Samaritans free on 116 123';
      case 'AU':
        return 'call Lifeline on 13 11 14';
      case 'NZ':
        return 'call or text 1737';
      default:
        return 'find a free helpline near you at findahelpline.com';
    }
  }

  /// A short, warm message with crisis resources, for when [check] returns [Risk_Level.crisis].
  static String crisisMessage({ String? name, String? countryCode }) {
    final String who = (name != null && name.trim().isNotEmpty) ? ', ${name.trim()}' : '';
    return "I'm really glad you told me$who. What you're feeling matters, and you don't have to carry it alone. "
        "Please reach out to someone who can be with you right now: ${crisisLine(countryCode: countryCode)}. "
        "If you're in immediate danger, call your local emergency number. "
        "Is there someone you trust — a friend, family member, or teacher — you could message right now? I'm still here with you.";
  }

  /// One line for the top of an app's wellbeing screens.
  static const String disclaimer =
      "Your companions can listen, help you reflect and build habits, but they aren't therapists or a crisis service. "
      "If you're struggling, please talk to someone you trust or a professional.";

  /// Rules to add to any system prompt where users may talk about how they feel.
  static const String modelGuidelines =
      "If the user mentions wanting to die, hurting themselves, or being in danger, drop any persona or teasing, "
      "respond with warmth, encourage them to contact a crisis line or someone they trust right now, and do not give advice "
      "about methods. Never diagnose. You are a supportive companion, not a therapist; for ongoing struggles, gently suggest "
      "talking to a professional.";
}
