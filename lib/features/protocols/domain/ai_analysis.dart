class AiAnalysis {
  final String verdict;
  final double score;
  final String summary;
  final List<PrintIssue> issues;
  final List<String> recommendations;

  const AiAnalysis({
    required this.verdict,
    required this.score,
    required this.summary,
    required this.issues,
    required this.recommendations,
  });

  factory AiAnalysis.fromJson(Map<String, dynamic> j) => AiAnalysis(
        verdict: j['verdict'] ?? 'неизвестно',
        score: (j['score'] as num?)?.toDouble() ?? 0,
        summary: j['summary'] ?? '',
        issues: (j['issues'] as List? ?? [])
            .map((e) => PrintIssue.fromJson(e as Map<String, dynamic>))
            .toList(),
        recommendations: List<String>.from(j['recommendations'] ?? []),
      );

  bool get hasIssues => issues.isNotEmpty;

  Map<String, dynamic> toJson() => {
        'verdict': verdict,
        'score': score,
        'summary': summary,
        'issues': issues.map((issue) => issue.toJson()).toList(),
        'recommendations': recommendations,
      };
}

class PrintIssue {
  final String type;
  final String severity;
  final String location;
  final String description;

  const PrintIssue({
    required this.type,
    required this.severity,
    required this.location,
    required this.description,
  });

  factory PrintIssue.fromJson(Map<String, dynamic> j) => PrintIssue(
        type: j['type'] ?? '',
        severity: j['severity'] ?? 'низкая',
        location: j['location'] ?? '',
        description: j['description'] ?? '',
      );

  Map<String, dynamic> toJson() => {
        'type': type,
        'severity': severity,
        'location': location,
        'description': description,
      };

  // Цвет по серьёзности
  static const _colors = {
    'низкая': 0xFF3A8C2F,
    'средняя': 0xFFC8A020,
    'высокая': 0xFFC82020,
  };
  int get severityColor => _colors[severity] ?? 0xFF808080;
}
