import 'dart:async';

import 'package:communist_plant/services/mlkit_vision.dart';
import 'package:communist_plant/services/vision/image_input.dart';
import 'package:communist_plant/services/vision/image_recognizer.dart';

/// Something an app wants to notice in a picture ("toothbrush", "healthy food", "workspace"),
/// described by words that ML Kit labels, detected text or a model's caption might use.
class Spot_Concept {
  const Spot_Concept(this.name, this.keywords, { this.category, this.label });

  /// Id used in code and storage, e.g. "toothbrush".
  final String name;
  /// Lower-case words or short phrases; any of them counts. Matched on word boundaries.
  final List<String> keywords;
  /// A habit category it supports ("hygiene", "health", "study"...), if any.
  final String? category;
  /// For people ("a toothbrush"). Defaults to [name].
  final String? label;

  String get displayName => label ?? name;
}

/// What [Object_Spotter.spot] saw.
class Spot_Result {
  const Spot_Result({ required this.analysis, required this.caption, required this.scores, this.captionedBy });

  final Image_Analysis analysis;
  /// A model's caption when one was available, else ML Kit's summary.
  final String caption;
  final String? captionedBy;
  /// Concept name → confidence (0.0 - 1.0), only concepts that matched, highest first.
  final Map<String, double> scores;

  String? get best => scores.isEmpty ? null : scores.keys.first;
  bool matches(String concept, { double minScore = 0.35 }) => (scores[concept] ?? 0.0) >= minScore;
  bool get hasFace => analysis.faces.isNotEmpty;
  bool get isSmiling => analysis.faces.any((f) => f.isSmiling);
  String get text => analysis.text;

  Map<String, dynamic> toJson() => <String, dynamic>{ 'caption': caption, 'captionedBy': captionedBy, 'scores': scores, ...analysis.toJson() };
}

/// Spots everyday concepts in camera frames: combines ML Kit (labels, objects, text, faces) with an optional
/// vision model caption from an [Image_Recognizer], and scores each [Spot_Concept] by where its keywords show up.
/// Built for habit proof ("show me your toothbrush"), healthy-food tips, homework help and the like.
class Object_Spotter {
  Object_Spotter({ Image_Recognizer? recognizer, List<Spot_Concept>? concepts })
    : recognizer = recognizer ?? Image_Recognizer(),
      concepts = concepts ?? defaultConcepts;

  final Image_Recognizer recognizer;
  final List<Spot_Concept> concepts;

  static const List<Spot_Concept> defaultConcepts = <Spot_Concept>[
    // hygiene
    Spot_Concept('toothbrush', <String>['toothbrush', 'toothpaste', 'dental', 'brushing teeth', 'tooth'], category: 'hygiene', label: 'a toothbrush'),
    Spot_Concept('bathroom', <String>['bathroom', 'sink', 'shower', 'bathtub', 'towel', 'soap', 'faucet', 'tap', 'mirror'], category: 'hygiene', label: 'a bathroom'),
    Spot_Concept('skincare', <String>['lotion', 'cosmetics', 'skincare', 'moisturizer', 'cream', 'sunscreen', 'face wash'], category: 'hygiene', label: 'skincare'),
    // health
    Spot_Concept('water', <String>['water', 'water bottle', 'bottle', 'glass of water', 'drinking water', 'tumbler'], category: 'health', label: 'water'),
    Spot_Concept('healthy_food', <String>['fruit', 'vegetable', 'salad', 'apple', 'banana', 'orange', 'broccoli', 'carrot', 'berries', 'berry', 'grape', 'lettuce', 'tomato', 'avocado', 'produce', 'leaf vegetable', 'oatmeal', 'nuts'], category: 'health', label: 'healthy food'),
    Spot_Concept('treat', <String>['cake', 'cookie', 'candy', 'chocolate', 'donut', 'doughnut', 'pizza', 'burger', 'hamburger', 'cheeseburger', 'fries', 'french fries', 'soda', 'ice cream', 'dessert', 'chips', 'fast food', 'junk food', 'snack'], category: 'health', label: 'a treat'),
    Spot_Concept('meal', <String>['food', 'meal', 'dish', 'plate', 'bowl', 'cuisine', 'lunch', 'dinner', 'breakfast', 'sandwich', 'rice', 'pasta', 'soup'], category: 'health', label: 'a meal'),
    Spot_Concept('exercise', <String>['sneaker', 'running shoe', 'shoe', 'gym', 'dumbbell', 'weights', 'yoga', 'yoga mat', 'bicycle', 'bike', 'sport', 'sports', 'running', 'jogging', 'exercise', 'treadmill', 'ball'], category: 'health', label: 'exercise gear'),
    Spot_Concept('medicine', <String>['pill', 'pills', 'medicine', 'medication', 'tablet', 'capsule', 'vitamin', 'pharmacy', 'prescription'], category: 'health', label: 'your meds'),
    Spot_Concept('outdoors', <String>['sky', 'tree', 'park', 'grass', 'sunlight', 'sunset', 'sunrise', 'cloud', 'nature', 'garden', 'beach', 'mountain', 'outdoor', 'outdoors', 'street'], category: 'health', label: 'the outdoors'),
    Spot_Concept('bed', <String>['bed', 'pillow', 'bedroom', 'blanket', 'duvet', 'bedding', 'sheets'], category: 'health', label: 'your bed'),
    // study & work
    Spot_Concept('study', <String>['book', 'notebook', 'paper', 'textbook', 'homework', 'pen', 'pencil', 'handwriting', 'worksheet', 'page', 'library', 'flashcard', 'whiteboard', 'chalkboard', 'equation', 'diagram'], category: 'study', label: 'study materials'),
    Spot_Concept('workspace', <String>['laptop', 'computer', 'keyboard', 'monitor', 'desk', 'screen', 'office', 'mouse', 'display', 'workstation'], category: 'work', label: 'your workspace'),
    Spot_Concept('phone', <String>['mobile phone', 'cell phone', 'smartphone', 'phone', 'iphone', 'gadget'], label: 'a phone'),
    // home
    Spot_Concept('cleaning', <String>['broom', 'mop', 'vacuum', 'sponge', 'cleaning', 'dishwasher', 'detergent', 'spray bottle', 'trash bag', 'bin'], category: 'home', label: 'cleaning supplies'),
    Spot_Concept('laundry', <String>['laundry', 'washing machine', 'clothes', 'clothing', 'shirt', 'basket', 'hanger', 'dryer', 'folded'], category: 'home', label: 'laundry'),
    Spot_Concept('dishes', <String>['dish', 'dishes', 'plate', 'cutlery', 'kitchen', 'sink', 'cup', 'mug', 'tableware'], category: 'home', label: 'the dishes'),
    Spot_Concept('plant', <String>['plant', 'houseplant', 'flower', 'flowerpot', 'succulent', 'leaf'], category: 'home', label: 'a plant'),
    Spot_Concept('pet', <String>['dog', 'cat', 'pet', 'puppy', 'kitten', 'bird', 'fish', 'hamster', 'rabbit'], category: 'social', label: 'a pet'),
    // people
    Spot_Concept('smile', <String>['smile', 'smiling', 'laugh', 'laughing', 'happy', 'grin'], category: 'mind', label: 'a smile'),
    Spot_Concept('person', <String>['person', 'people', 'face', 'selfie', 'portrait', 'man', 'woman', 'child'], category: 'social', label: 'a person'),
    Spot_Concept('mess', <String>['mess', 'messy', 'clutter', 'cluttered', 'pile', 'untidy', 'junk'], category: 'home', label: 'a mess'),
  ];

  Spot_Concept? concept(String name) {
    for (final Spot_Concept c in concepts) if (c.name == name) return c;
    return null;
  }

  /// Concepts supporting [category] (for "what counts as proof" pickers).
  List<Spot_Concept> forCategory(String category) => concepts.where((c) => c.category == category).toList();

  /// Recognizes [image] and scores every concept. [caption]: ask the vision model too (slower, smarter).
  Future<Spot_Result> spot(Image_Input image, { bool caption = true, String? prompt, String? system }) async {
    final String previous = recognizer.prompt;
    if (prompt != null) recognizer.prompt = prompt;
    try {
      final Image_Description d = await recognizer.recognize(image, caption: caption, system: system);
      return Spot_Result(analysis: d.analysis, caption: d.caption, captionedBy: d.captionedBy, scores: matchConcepts(d.analysis, caption: d.captionedBy != null ? d.caption : ''));
    } finally {
      recognizer.prompt = previous;
    }
  }

  /// True when [image] shows [conceptName] (see [Spot_Result.matches]).
  Future<bool> verify(Image_Input image, String conceptName, { double minScore = 0.35 }) async =>
      (await spot(image)).matches(conceptName, minScore: minScore);

  /// Scores concepts against ML Kit's findings and a caption. Pure and synchronous (handy for tests):
  ///  * an image label naming a keyword counts with that label's confidence,
  ///  * an object label counts at 90% of its confidence,
  ///  * a keyword in the caption counts 0.75, in recognized text 0.5,
  ///  * a smiling face counts 0.9 for "smile", any face 0.8 for "person".
  /// Each concept keeps its best score; results are sorted, best first.
  Map<String, double> matchConcepts(Image_Analysis analysis, { String caption = '' }) {
    final Map<String, double> scores = <String, double>{};
    void bump(String name, double s) { if (s > (scores[name] ?? 0.0)) scores[name] = s; }

    final String captionLower = caption.toLowerCase();
    final String textLower = analysis.text.toLowerCase();
    for (final Spot_Concept c in concepts) {
      for (final String k in c.keywords) {
        final RegExp word = RegExp('\\b${RegExp.escape(k)}s?\\b');
        for (final Vision_Label l in analysis.labels) {
          if (word.hasMatch(l.label.toLowerCase())) bump(c.name, l.confidence);
        }
        for (final Vision_Object o in analysis.objects) {
          for (final Vision_Label l in o.labels) if (word.hasMatch(l.label.toLowerCase())) bump(c.name, l.confidence * 0.9);
        }
        if (captionLower.isNotEmpty && word.hasMatch(captionLower)) bump(c.name, 0.75);
        if (textLower.isNotEmpty && word.hasMatch(textLower)) bump(c.name, 0.5);
      }
    }
    if (analysis.faces.isNotEmpty) {
      bump('person', 0.8);
      if (analysis.faces.any((f) => f.isSmiling)) bump('smile', 0.9);
    }
    scores.removeWhere((name, _) => concept(name) == null); // only known concepts (faces add person/smile)
    final List<MapEntry<String, double>> sorted = scores.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    return Map<String, double>.fromEntries(sorted);
  }
}
