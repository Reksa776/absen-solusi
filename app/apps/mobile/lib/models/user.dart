class User {
  const User({
    required this.id,
    required this.email,
    required this.name,
    required this.status,
  });

  factory User.fromJson(Map<String, dynamic> json) {
    return User(
      id: json['id'] as String? ?? '',
      email: json['email'] as String? ?? '',
      name: json['name'] as String? ?? '',
      status: json['status'] as String? ?? 'ACTIVE',
    );
  }

  final String id;
  final String email;
  final String name;
  final String status;

  Map<String, dynamic> toJson() => {
    'id': id,
    'email': email,
    'name': name,
    'status': status,
  };
}
