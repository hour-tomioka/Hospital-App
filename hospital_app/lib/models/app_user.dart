/// The logged-in account, as the API returns it in "patient".
class AppUser {
  final String id;
  final String fullName;
  final String email;
  final String phone;
  final String role;
  final String? doctorId;

  const AppUser({
    required this.id,
    required this.fullName,
    required this.email,
    required this.phone,
    required this.role,
    this.doctorId,
  });

  bool get isPatient => role == 'patient';

  factory AppUser.fromJson(Map<String, dynamic> json) {
    return AppUser(
      id: json['id']?.toString() ?? '',
      fullName: json['fullName']?.toString() ?? '',
      email: json['email']?.toString() ?? '',
      phone: json['phone']?.toString() ?? '',
      role: json['role']?.toString() ?? 'patient',
      doctorId: json['doctorId']?.toString(),
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'fullName': fullName,
    'email': email,
    'phone': phone,
    'role': role,
    if (doctorId != null) 'doctorId': doctorId,
  };
}
