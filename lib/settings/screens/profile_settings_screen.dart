import 'dart:async';
import 'dart:io';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:image_picker/image_picker.dart';

import '../../auth/services/oneova_biometrics_service.dart';
import '../../auth/services/oneova_username_service.dart';
import '../../backend/storage_service.dart';
import '../../backend/user_service.dart';
import '../../providers/settings_provider.dart';
import '../../shared/services/draft_store.dart';
import '../../shared/services/oneova_feature_tour_service.dart';
import '../../shared/theme/app_theme.dart';
import '../../shared/undo/undo_manager.dart';
import '../commands/update_setting_command.dart';
import '../widgets/oneova_about_account_sheet.dart';
import '../widgets/oneova_profile_qr_sheet.dart';
import '../widgets/settings_kit.dart';
import '../../auth/widgets/profile_completion_reminder_card.dart';
import '../widgets/oneova_ai_bio_sheet.dart';
import '../profile_options/category_niche_section.dart';
import '../profile_options/photo_framer_screen.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_storage/firebase_storage.dart' show SettableMetadata;
import '../../shared/widgets/oneova_voice_typing_button.dart';
import '../../shared/location/oneova_location_detector.dart';

/// Oneova Profile 2.0 Settings Screen
///
/// Features:
/// - Avatar & Cover Photo uploads (direct to Firebase Storage)
/// - Real-time Username availability check with cooldown protection
/// - Pronouns & Creator Niche / Category picker
/// - Account Type switcher: Personal / Creator / Business
/// - Business-specific fields (Email, Phone, Hours, Shop catalog)
/// - Multiple external Links in Bio manager
/// - Location metadata
/// - My Profile QR Code modal (instant offline/online sharing)
/// - Verification request flow and "About this account" transparency
/// - Instant debounced auto-save across local DraftStore and Cloud Firestore
class ProfileSettingsScreen extends ConsumerStatefulWidget {
  const ProfileSettingsScreen({super.key});

  @override
  ConsumerState<ProfileSettingsScreen> createState() => _ProfileSettingsScreenState();
}

class _ProfileSettingsScreenState extends ConsumerState<ProfileSettingsScreen> {
  final _displayNameController = TextEditingController();
  final _usernameController = TextEditingController();
  final _bioController = TextEditingController();
  final _locationController = TextEditingController();

  bool _initialized = false;
  Timer? _debounce;
  Timer? _usernameDebounce;
  late Map<String, dynamic> _lastSavedProfile;

  // Username validation state
  bool _isCheckingUsername = false;
  bool? _isUsernameValid;
  String _usernameStatusMessage = '';
  String _savedUsername = '';

  // Uploading state
  bool _isUploadingAvatar = false;
  bool _isUploadingCover = false;
  // Framed photo shown right away while it uploads.
  Uint8List? _pendingAvatar;
  Uint8List? _pendingCover;

  @override
  void dispose() {
    _debounce?.cancel();
    _usernameDebounce?.cancel();
    _displayNameController.dispose();
    _usernameController.dispose();
    _bioController.dispose();
    _locationController.dispose();
    super.dispose();
  }

  void _onFieldChanged(Map<String, dynamic> currentProfile) {
    // Write in-flight draft to DraftStore
    DraftStore.instance.setDraft(DraftStore.profileDisplayNameKey, _displayNameController.text);
    DraftStore.instance.setDraft(DraftStore.profileBioKey, _bioController.text);

    if (_debounce?.isActive ?? false) _debounce!.cancel();
    _debounce = Timer(const Duration(milliseconds: 700), () {
      _autoSave(currentProfile);
    });
  }

  void _onUsernameChanged(String newUsername, String currentUid, Map<String, dynamic> currentProfile) {
    _usernameDebounce?.cancel();
    final clean = newUsername.trim().toLowerCase().replaceAll('@', '');

    if (clean == _savedUsername) {
      setState(() {
        _isCheckingUsername = false;
        _isUsernameValid = null;
        _usernameStatusMessage = '';
      });
      return;
    }

    setState(() {
      _isCheckingUsername = true;
      _isUsernameValid = null;
      _usernameStatusMessage = 'Checking…';
    });

    _usernameDebounce = Timer(const Duration(milliseconds: 600), () async {
      final service = ref.read(oneovaUsernameServiceProvider);
      final result = await service.validateAndCheckAvailability(
        clean,
        currentUserId: currentUid,
        accountType: currentProfile['accountType'] as String?,
      );
      if (!mounted || _usernameController.text.trim().toLowerCase().replaceAll('@', '') != clean) return;
      if (!result.isValidAndAvailable) {
        setState(() {
          _isCheckingUsername = false;
          _isUsernameValid = false;
          _usernameStatusMessage = result.message ?? 'This username can\'t be used';
        });
        return;
      }
      // Valid and free: claim it right away so nobody else can take it.
      try {
        await service.claimUsername(currentUid, clean);
        if (!mounted) return;
        _savedUsername = clean;
        setState(() {
          _isCheckingUsername = false;
          _isUsernameValid = true;
          _usernameStatusMessage = 'Saved · you are now @$clean';
        });
        _autoSave(currentProfile);
      } catch (_) {
        if (!mounted) return;
        setState(() {
          _isCheckingUsername = false;
          _isUsernameValid = false;
          _usernameStatusMessage = 'Someone just took @$clean. Try another.';
        });
      }
    });
  }

  void _autoSave(Map<String, dynamic> currentProfile) {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;

    final newProfile = {
      ...currentProfile,
      'displayName': _displayNameController.text.trim(),
      if (_savedUsername.isNotEmpty) 'username': _savedUsername,
      'bio': _bioController.text.trim(),
      'location': _locationController.text.trim(),
    }..remove('businessDetails');

    final command = UpdateSettingCommand(
      ref: ref,
      category: 'profile',
      undoData: _lastSavedProfile,
      data: newProfile,
      name: 'Update Profile',
    );

    ref.read(undoManagerProvider.notifier).executeAndRegister(command);
    _lastSavedProfile = newProfile;

    // Simultaneously sync to users/{uid} collection for public profile parity
    ref.read(userProvider.notifier).updateUserProfile(uid, {
      'fullName': _displayNameController.text.trim(),
      'displayName': _displayNameController.text.trim(),
      'bio': _bioController.text.trim(),
      'location': _locationController.text.trim(),
      'accountType': newProfile['accountType'] ?? 'personal',
      'category': newProfile['category'] ?? '',
      'pronouns': newProfile['pronouns'] ?? '',
      'links': newProfile['links'] ?? [],
    });
  }

  Future<void> _showPhotoOptionsSheet({required bool isCover, String? currentPhotoUrl}) async {
    final hasPhoto = currentPhotoUrl != null && currentPhotoUrl.trim().isNotEmpty;

    showModalBottomSheet(
      context: context,
      backgroundColor: context.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(AppRadius.xl)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 38,
                height: 4,
                margin: const EdgeInsets.only(bottom: 12),
                decoration: BoxDecoration(color: context.border, borderRadius: BorderRadius.circular(2)),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 6),
                child: Row(
                  children: [
                    Text(
                      isCover ? 'Update Cover Photo' : 'Update Profile Photo',
                      style: GoogleFonts.inter(
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                        color: ctx.textPrimary,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              ListTile(
                leading: Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: AppColors.brandBlue.withValues(alpha: 0.12),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(Icons.camera_alt_rounded, size: 20, color: AppColors.brandBlue),
                ),
                title: Text('Take Photo', style: GoogleFonts.inter(fontSize: 13.5, fontWeight: FontWeight.w600, color: ctx.textPrimary)),
                subtitle: Text('Capture with device camera', style: GoogleFonts.inter(fontSize: 11.5, color: ctx.textSecondary)),
                onTap: () {
                  Navigator.pop(ctx);
                  _pickAndUploadImage(isCover: isCover, source: ImageSource.camera);
                },
              ),
              ListTile(
                leading: Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: AppColors.brandBlue.withValues(alpha: 0.12),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(Icons.photo_library_rounded, size: 20, color: AppColors.brandBlue),
                ),
                title: Text('Choose from Gallery', style: GoogleFonts.inter(fontSize: 13.5, fontWeight: FontWeight.w600, color: ctx.textPrimary)),
                subtitle: Text('Select from your photo library', style: GoogleFonts.inter(fontSize: 11.5, color: ctx.textSecondary)),
                onTap: () {
                  Navigator.pop(ctx);
                  _pickAndUploadImage(isCover: isCover, source: ImageSource.gallery);
                },
              ),
              if (hasPhoto)
                ListTile(
                  leading: Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: AppColors.brandPink.withValues(alpha: 0.12),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(Icons.delete_outline_rounded, size: 20, color: AppColors.brandPink),
                  ),
                  title: Text('Remove Photo', style: GoogleFonts.inter(fontSize: 13.5, fontWeight: FontWeight.w600, color: AppColors.brandPink)),
                  subtitle: Text('Reset to default Oneova styling', style: GoogleFonts.inter(fontSize: 11.5, color: ctx.textSecondary)),
                  onTap: () {
                    Navigator.pop(ctx);
                    _removePhoto(isCover: isCover);
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _removePhoto({required bool isCover}) async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    final fieldKey = isCover ? 'coverPhotoUrl' : 'profilePhotoUrl';

    HapticFeedback.mediumImpact();
    setState(() => isCover ? _pendingCover = null : _pendingAvatar = null);
    await FirebaseFirestore.instance.collection('users').doc(uid).set({
      fieldKey: '',
      if (!isCover) ...{'photoUrl': '', 'avatarUrl': ''},
      'updatedAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));
    ref.read(settingsProvider.notifier).updateSetting('profile', fieldKey, '');
    if (!isCover) {
      await FirebaseAuth.instance.currentUser?.updatePhotoURL(null);
    }
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('${isCover ? "Cover" : "Profile"} photo removed'),
          backgroundColor: AppColors.brandBlue,
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  Future<void> _pickAndUploadImage({required bool isCover, required ImageSource source}) async {
    final picker = ImagePicker();
    final picked = await picker.pickImage(source: source, imageQuality: 95, maxWidth: 2400, maxHeight: 2400);

    if (picked == null || !mounted) return;

    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;

    // Frame it exactly as it will show (3:1 cover, round photo) before uploading.
    final framed = await PhotoFramerScreen.open(context, file: File(picked.path), isCover: isCover);
    if (framed == null || !mounted) return;

    setState(() {
      if (isCover) {
        _isUploadingCover = true;
        _pendingCover = framed;
      } else {
        _isUploadingAvatar = true;
        _pendingAvatar = framed;
      }
    });

    try {
      final storage = ref.read(storageServiceProvider);
      final path = 'users/$uid/${isCover ? "cover" : "avatar"}_${DateTime.now().millisecondsSinceEpoch}.jpg';

      final url = await storage.uploadBytes(framed, path, metadata: SettableMetadata(contentType: 'image/jpeg'));
      if (url != null && mounted) {
        final fieldKey = isCover ? 'coverPhotoUrl' : 'profilePhotoUrl';
        // Every field other screens read, so the new photo shows everywhere at once.
        await FirebaseFirestore.instance.collection('users').doc(uid).set({
          fieldKey: url,
          if (!isCover) ...{'photoUrl': url, 'avatarUrl': url},
          '${isCover ? 'cover' : 'profilePhoto'}UpdatedAt': FieldValue.serverTimestamp(),
          'updatedAt': FieldValue.serverTimestamp(),
        }, SetOptions(merge: true));
        ref.read(settingsProvider.notifier).updateSetting('profile', fieldKey, url);
        if (!isCover) {
          await FirebaseAuth.instance.currentUser?.updatePhotoURL(url);
        }

        HapticFeedback.mediumImpact();
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(isCover ? 'Cover updated' : 'Profile photo updated'),
              backgroundColor: AppColors.brandBlue,
              behavior: SnackBarBehavior.floating,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.sm)),
            ),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() => isCover ? _pendingCover = null : _pendingAvatar = null);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Couldn’t upload the photo. Check your connection and try again.'),
            backgroundColor: AppColors.brandPink,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          if (isCover) {
            _isUploadingCover = false;
          } else {
            _isUploadingAvatar = false;
          }
        });
      }
    }
  }

  void _showAddLinkModal(Map<String, dynamic> profile) {
    final titleController = TextEditingController();
    final urlController = TextEditingController();

    showModalBottomSheet(
      context: context,
      backgroundColor: context.surface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(AppRadius.xl)),
      ),
      builder: (ctx) => Padding(
        padding: EdgeInsets.only(
          top: 20,
          left: 20,
          right: 20,
          bottom: MediaQuery.of(ctx).viewInsets.bottom + 24,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'Add External Link',
                  style: GoogleFonts.inter(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    color: ctx.textPrimary,
                  ),
                ),
                IconButton(
                  icon: Icon(Icons.close_rounded, color: ctx.textSecondary, size: 20),
                  onPressed: () => Navigator.pop(ctx),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Text(
              'LINK TITLE',
              style: GoogleFonts.inter(
                fontSize: 10.5,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.8,
                color: AppColors.brandBlue,
              ),
            ),
            const SizedBox(height: 6),
            TextField(
              controller: titleController,
              style: GoogleFonts.inter(fontSize: 13, color: ctx.textPrimary),
              decoration: InputDecoration(
                hintText: 'e.g. YouTube Channel, Merch, Spotify',
                hintStyle: GoogleFonts.inter(fontSize: 12.5, color: ctx.textMuted),
                suffixIcon: OneovaVoiceTypingButton(controller: titleController),
                filled: true,
                fillColor: ctx.surfaceMid,
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(AppRadius.sm),
                  borderSide: BorderSide(color: ctx.border),
                ),
              ),
            ),
            const SizedBox(height: 14),
            Text(
              'URL DESTINATION',
              style: GoogleFonts.inter(
                fontSize: 10.5,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.8,
                color: AppColors.brandBlue,
              ),
            ),
            const SizedBox(height: 6),
            TextField(
              controller: urlController,
              keyboardType: TextInputType.url,
              style: GoogleFonts.inter(fontSize: 13, color: ctx.textPrimary),
              decoration: InputDecoration(
                hintText: 'https://...',
                hintStyle: GoogleFonts.inter(fontSize: 12.5, color: ctx.textMuted),
                filled: true,
                fillColor: ctx.surfaceMid,
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(AppRadius.sm),
                  borderSide: BorderSide(color: ctx.border),
                ),
              ),
            ),
            const SizedBox(height: 20),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: () {
                  final title = titleController.text.trim();
                  var url = urlController.text.trim();
                  if (title.isEmpty || url.isEmpty) return;
                  if (!url.startsWith('http://') && !url.startsWith('https://')) {
                    url = 'https://$url';
                  }

                  final currentLinks = List<dynamic>.from(profile['links'] ?? []);
                  currentLinks.add({'title': title, 'url': url});

                  settingsWrite(
                    ref,
                    category: 'profile',
                    current: profile,
                    key: 'links',
                    value: currentLinks,
                    label: 'Links',
                  );

                  final uid = FirebaseAuth.instance.currentUser?.uid;
                  if (uid != null) {
                    ref.read(userProvider.notifier).updateUserProfile(uid, {'links': currentLinks});
                  }

                  Navigator.pop(ctx);
                },
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.brandBlue,
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.sm)),
                  elevation: 0,
                ),
                child: Text(
                  'Add Link',
                  style: GoogleFonts.inter(fontSize: 13, fontWeight: FontWeight.w700, color: Colors.white),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final settingsAsync = ref.watch(settingsProvider);
    final userAsync = ref.watch(currentUserProfileProvider);
    final appUser = userAsync.value;

    return Scaffold(
      backgroundColor: context.bg,
      appBar: AppBar(
        title: Row(
          children: [
            Text(
              'Edit Profile',
              style: GoogleFonts.inter(
                fontSize: 17,
                fontWeight: FontWeight.w800,
                color: context.topBarFg,
                letterSpacing: -0.3,
              ),
            ),
            const SizedBox(width: 8),
            const SettingsSaveIndicator(),
          ],
        ),
        backgroundColor: AppColors.brandBlue,
        elevation: 0,
        leading: IconButton(
          icon: Icon(Icons.arrow_back_ios_new, color: context.topBarFg, size: 18),
          onPressed: () => context.pop(),
        ),
      ),
      body: settingsAsync.when(
        loading: () => const Center(
          child: CircularProgressIndicator(color: AppColors.brandBlue),
        ),
        error: (e, s) => Center(
          child: Text('Error: $e', style: const TextStyle(color: AppColors.brandPink)),
        ),
        data: (settings) {
          final profile = settings['profile'] as Map<String, dynamic>? ?? {};

          if (!_initialized) {
            _displayNameController.text = profile['displayName'] ?? appUser?.fullName ?? '';
            _usernameController.text = appUser?.username ?? profile['username'] ?? '';
            _savedUsername = _usernameController.text.trim().toLowerCase();
            _bioController.text = profile['bio'] ?? appUser?.bio ?? '';
            _locationController.text = profile['location'] ?? appUser?.location ?? '';

            _lastSavedProfile = profile;
            _initialized = true;
          }

          final selectedAccountType = profile['accountType'] as String? ?? appUser?.accountType ?? 'personal';
          final selectedCategory = profile['category'] as String? ?? appUser?.category ?? '';
          final selectedPronoun = profile['pronouns'] as String? ?? appUser?.pronouns ?? '';
          final links = List<dynamic>.from(profile['links'] ?? appUser?.links ?? []);
          final coverUrl = profile['coverPhotoUrl'] ?? appUser?.coverPhotoUrl;
          final avatarUrl = profile['profilePhotoUrl'] ?? appUser?.profilePhotoUrl;

          return ListView(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
            children: [
              // 0. Algorithmic Profile Completion Reminder Card (auto-calculates % and missing inputs)
              const ProfileCompletionReminderCard(),
              const SizedBox(height: 14),

              // 1. Cover & Avatar Visual Branding Block
              _buildCoverAndAvatarHeader(context, coverUrl: coverUrl, avatarUrl: avatarUrl),
              const SizedBox(height: 20),

              // 2. Core Identity Group
              _buildGroupContainer(
                context,
                title: 'CORE IDENTITY',
                children: [
                  _buildInputLabel('DISPLAY NAME'),
                  const SizedBox(height: 6),
                  TextField(
                    controller: _displayNameController,
                    onChanged: (_) => _onFieldChanged(profile),
                    style: GoogleFonts.inter(fontSize: 13.0, fontWeight: FontWeight.w600, color: context.textPrimary),
                    decoration: _inputDecoration(
                      context,
                      hint: 'Official Creator Name',
                      suffixIcon: OneovaVoiceTypingButton(
                        controller: _displayNameController,
                        onChanged: (_) => _onFieldChanged(profile),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),

                  _buildInputLabel('HANDLE / USERNAME'),
                  const SizedBox(height: 6),
                  TextField(
                    controller: _usernameController,
                    onChanged: (val) => _onUsernameChanged(val, appUser?.id ?? '', profile),
                    style: GoogleFonts.inter(fontSize: 13.0, fontWeight: FontWeight.w600, color: AppColors.brandPink),
                    decoration: _inputDecoration(
                      context,
                      hint: 'username',
                      prefixText: '@',
                      suffixIcon: _isCheckingUsername
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: Padding(
                                padding: EdgeInsets.all(12),
                                child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.brandBlue),
                              ),
                            )
                          : _isUsernameValid == true
                              ? const Icon(Icons.check_circle_rounded, color: Color(0xFF10B981), size: 18)
                              : _isUsernameValid == false
                                  ? const Icon(Icons.error_outline_rounded, color: AppColors.brandPink, size: 18)
                                  : null,
                    ),
                  ),
                  if (_usernameStatusMessage.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      _usernameStatusMessage,
                      style: GoogleFonts.inter(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: _isUsernameValid == true ? const Color(0xFF10B981) : AppColors.brandPink,
                      ),
                    ),
                  ],
                  const SizedBox(height: 16),

                  _buildInputLabel('PRONOUNS'),
                  const SizedBox(height: 8),
                  PronounPicker(profile: profile, selected: selectedPronoun),
                  const SizedBox(height: 16),

                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      _buildInputLabel('CREATOR BIO'),
                      InkWell(
                        onTap: () {
                          HapticFeedback.lightImpact();
                          OneovaAiBioSheet.show(
                            context,
                            currentDisplayName: _displayNameController.text,
                            currentUsername: _usernameController.text,
                            currentCategory: selectedCategory,
                            accountType: selectedAccountType,
                            location: _locationController.text,
                            pronouns: selectedPronoun,
                            currentBio: _bioController.text,
                            onBioSelected: (newBio) {
                              _bioController.text = newBio;
                              _onFieldChanged(profile);
                            },
                          );
                        },
                        borderRadius: BorderRadius.circular(AppRadius.full),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                          decoration: BoxDecoration(
                            gradient: const LinearGradient(
                              colors: [AppColors.brandBlue, AppColors.brandPink],
                            ),
                            borderRadius: BorderRadius.circular(AppRadius.full),
                            boxShadow: [
                              BoxShadow(
                                color: AppColors.brandPink.withValues(alpha: 0.3),
                                blurRadius: 6,
                                offset: const Offset(0, 2),
                              ),
                            ],
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.auto_awesome_rounded, size: 12, color: Colors.white),
                              const SizedBox(width: 4),
                              Text(
                                'AI Bio Assist',
                                style: GoogleFonts.inter(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w700,
                                  color: Colors.white,
                                  letterSpacing: 0.2,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  TextField(
                    controller: _bioController,
                    onChanged: (_) => _onFieldChanged(profile),
                    maxLines: 3,
                    maxLength: 150,
                    style: GoogleFonts.inter(fontSize: 13.0, color: context.textPrimary, height: 1.4),
                    decoration: _inputDecoration(
                      context,
                      hint: 'Tell your audience about your style and studio vision...',
                      suffixIcon: OneovaVoiceTypingButton(
                        controller: _bioController,
                        onChanged: (_) => _onFieldChanged(profile),
                        showTranslateAction: true,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),

              // 3. Category & niche (lists come from app_config/profile_options)
              _buildGroupContainer(
                context,
                title: 'CATEGORY & NICHE',
                children: [
                  CategoryNicheSection(
                    profile: profile,
                    savedCategory: (profile['categoryId'] as String?)?.isNotEmpty == true && profile['categoryId'] != 'custom'
                        ? profile['categoryId'] as String
                        : selectedCategory,
                    savedNiches: List<String>.from(profile['niches'] as List? ?? const []),
                  ),
                ],
              ),
              const SizedBox(height: 16),

              // 4. Account Type (Personal / Creator / Business)
              _buildGroupContainer(
                context,
                title: 'ACCOUNT TYPE',
                children: [
                  Row(
                    children: [
                      _buildAccountTypeOption(
                        context,
                        type: 'personal',
                        label: 'Personal',
                        icon: Icons.person_rounded,
                        isSelected: selectedAccountType == 'personal',
                        onTap: () => settingsWrite(ref, category: 'profile', current: profile, key: 'accountType', value: 'personal', label: 'Account Type'),
                      ),
                      const SizedBox(width: 8),
                      _buildAccountTypeOption(
                        context,
                        type: 'creator',
                        label: 'Creator Pro',
                        icon: Icons.auto_awesome_rounded,
                        isSelected: selectedAccountType == 'creator',
                        onTap: () => settingsWrite(ref, category: 'profile', current: profile, key: 'accountType', value: 'creator', label: 'Account Type'),
                      ),
                      const SizedBox(width: 8),
                      _buildAccountTypeOption(
                        context,
                        type: 'business',
                        label: 'Business',
                        icon: Icons.storefront_rounded,
                        isSelected: selectedAccountType == 'business',
                        onTap: () => settingsWrite(ref, category: 'profile', current: profile, key: 'accountType', value: 'business', label: 'Account Type'),
                      ),
                    ],
                  ),
                  if (selectedAccountType == 'business') ...[
                    const SizedBox(height: 14),
                    const Divider(height: 1),
                    const SizedBox(height: 6),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.storefront_rounded, color: AppColors.brandBlue),
                      title: Text('Business details live in Store settings',
                          style: GoogleFonts.inter(fontSize: 13, fontWeight: FontWeight.w700, color: context.textPrimary)),
                      subtitle: Text('Business email, phone, hours, legal name and currency',
                          style: GoogleFonts.inter(fontSize: 11.5, color: context.textSecondary)),
                      trailing: Icon(Icons.chevron_right_rounded, color: context.textSecondary),
                      onTap: () => context.push('/business/settings?tab=business'),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 16),

              // 5. Links in Bio
              _buildGroupContainer(
                context,
                title: 'LINKS IN BIO',
                action: TextButton.icon(
                  onPressed: () => _showAddLinkModal(profile),
                  icon: const Icon(Icons.add_rounded, size: 16, color: AppColors.brandBlue),
                  label: Text('Add Link', style: GoogleFonts.inter(fontSize: 12, fontWeight: FontWeight.w700, color: AppColors.brandBlue)),
                ),
                children: [
                  if (links.isEmpty)
                    Text(
                      'No links added yet. Add external channels to direct followers to your portfolio or storefront.',
                      style: GoogleFonts.inter(fontSize: 12, color: context.textMuted),
                    )
                  else
                    ...links.asMap().entries.map((entry) {
                      final index = entry.key;
                      final link = entry.value as Map<String, dynamic>;
                      return Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        decoration: BoxDecoration(
                          color: context.surfaceMid,
                          borderRadius: BorderRadius.circular(AppRadius.sm),
                          border: Border.all(color: context.border, width: 1.0),
                        ),
                        child: Row(
                          children: [
                            const Icon(Icons.link_rounded, size: 16, color: AppColors.brandBlue),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    link['title']?.toString() ?? 'Link',
                                    style: GoogleFonts.inter(fontSize: 12.5, fontWeight: FontWeight.w700, color: context.textPrimary),
                                  ),
                                  Text(
                                    link['url']?.toString() ?? '',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: GoogleFonts.inter(fontSize: 11, color: context.textSecondary),
                                  ),
                                ],
                              ),
                            ),
                            IconButton(
                              icon: const Icon(Icons.delete_outline_rounded, size: 18, color: AppColors.brandPink),
                              onPressed: () {
                                final updated = List<dynamic>.from(links)..removeAt(index);
                                settingsWrite(ref, category: 'profile', current: profile, key: 'links', value: updated, label: 'Delete Link');
                              },
                            ),
                          ],
                        ),
                      );
                    }),
                ],
              ),
              const SizedBox(height: 16),

              // 6. Location (Optional)
              _buildGroupContainer(
                context,
                title: 'LOCATION',
                children: [
                  TextField(
                    controller: _locationController,
                    onChanged: (_) => _onFieldChanged(profile),
                    style: GoogleFonts.inter(fontSize: 13, color: context.textPrimary),
                    decoration: _inputDecoration(
                      context,
                      hint: 'City, Country (e.g. Lagos, Nigeria / London, UK)',
                      prefixIcon: const Icon(Icons.location_on_outlined, size: 18, color: AppColors.brandBlue),
                      suffixIcon: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          OneovaAutoLocationButton(
                            controller: _locationController,
                            onLocationDetected: (result) {
                              _onFieldChanged(profile);
                            },
                          ),
                          OneovaVoiceTypingButton(
                            controller: _locationController,
                            onChanged: (_) => _onFieldChanged(profile),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),

              // 7. Creator Tools & Transparency (QR, Verification, About)
              _buildGroupContainer(
                context,
                title: 'CREATOR TRANSPARENCY & TOOLS',
                children: [
                  _buildActionTile(
                    context,
                    icon: Icons.qr_code_2_rounded,
                    title: 'My Profile QR Code',
                    subtitle: 'Show high-contrast card for instant offline scanning',
                    accentColor: AppColors.brandBlue,
                    onTap: () {
                      if (appUser != null) OneovaProfileQrSheet.show(context, appUser);
                    },
                  ),
                  const SizedBox(height: 8),
                  _buildActionTile(
                    context,
                    icon: Icons.verified_user_outlined,
                    title: appUser?.isVerified == true ? 'Verification Badge Active' : 'Request Verification Badge',
                    subtitle: appUser?.isVerified == true
                        ? 'Official studio trust badge confirmed on profile'
                        : 'Submit legal identity to get official blue check badge',
                    accentColor: appUser?.isVerified == true ? const Color(0xFF10B981) : AppColors.brandBlue,
                    trailing: appUser?.isVerified == true ? const Icon(Icons.check_circle_rounded, color: Color(0xFF10B981), size: 18) : null,
                    onTap: () {
                      context.push('/id');
                    },
                  ),
                  const SizedBox(height: 8),
                  _buildActionTile(
                    context,
                    icon: Icons.info_outline_rounded,
                    title: 'About This Account',
                    subtitle: 'Account join date, location, and username history',
                    accentColor: AppColors.brandPink,
                    onTap: () {
                      if (appUser != null) OneovaAboutAccountSheet.show(context, appUser);
                    },
                  ),
                ],
              ),
              const SizedBox(height: 16),

              // 8. Hardware Biometrics & Tour
              _buildBiometricsAndTour(context),
              const SizedBox(height: 20),
            ],
          );
        },
      ),
    );
  }

  Widget _buildCoverAndAvatarHeader(
    BuildContext context, {
    String? coverUrl,
    String? avatarUrl,
  }) {
    final hasCover = _pendingCover != null || (coverUrl != null && coverUrl.isNotEmpty);
    final hasAvatar = _pendingAvatar != null || (avatarUrl != null && avatarUrl.isNotEmpty);
    final ImageProvider? coverImage = _pendingCover != null
        ? MemoryImage(_pendingCover!)
        : (hasCover ? NetworkImage(coverUrl!) : null);
    final ImageProvider? avatarImage = _pendingAvatar != null
        ? MemoryImage(_pendingAvatar!)
        : (hasAvatar ? NetworkImage(avatarUrl!) : null);

    Widget pill(IconData icon, String label, VoidCallback onTap) => Material(
          color: Colors.black.withValues(alpha: 0.55),
          borderRadius: BorderRadius.circular(AppRadius.full),
          child: InkWell(
            borderRadius: BorderRadius.circular(AppRadius.full),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(icon, size: 14, color: Colors.white),
                const SizedBox(width: 5),
                Text(label, style: GoogleFonts.inter(fontSize: 11.5, fontWeight: FontWeight.w700, color: Colors.white)),
              ]),
            ),
          ),
        );

    return Container(
      decoration: BoxDecoration(
        color: context.surface,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: context.border, width: 1.0),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          // Cover: the same 3:1 banner people see on your profile.
          AspectRatio(
            aspectRatio: coverAspect,
            child: Stack(fit: StackFit.expand, children: [
              GestureDetector(
                onTap: () => _showPhotoOptionsSheet(isCover: true, currentPhotoUrl: coverUrl),
                child: Container(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: [AppColors.brandBlue, Color.lerp(AppColors.brandBlue, AppColors.brandPink, 0.55)!],
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    ),
                    image: coverImage != null ? DecorationImage(image: coverImage, fit: BoxFit.cover) : null,
                  ),
                  child: hasCover
                      ? null
                      : Center(
                          child: Column(mainAxisSize: MainAxisSize.min, children: [
                            const Icon(Icons.add_photo_alternate_rounded, color: Colors.white, size: 26),
                            const SizedBox(height: 4),
                            Text('Add a cover', style: GoogleFonts.inter(fontSize: 12, fontWeight: FontWeight.w700, color: Colors.white)),
                          ]),
                        ),
                ),
              ),
              if (_isUploadingCover)
                const ColoredBox(
                  color: Colors.black38,
                  child: Center(child: SizedBox(width: 26, height: 26, child: CircularProgressIndicator(strokeWidth: 2.5, color: Colors.white))),
                ),
              if (hasCover)
                Positioned(
                  top: 8,
                  right: 8,
                  child: pill(Icons.edit_rounded, 'Change cover', () => _showPhotoOptionsSheet(isCover: true, currentPhotoUrl: coverUrl)),
                ),
            ]),
          ),

          // Photo overlapping the cover, like on the profile.
          Transform.translate(
            offset: const Offset(0, -36),
            child: Column(
              children: [
                GestureDetector(
                  onTap: () => _showPhotoOptionsSheet(isCover: false, currentPhotoUrl: avatarUrl),
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Container(
                        padding: const EdgeInsets.all(3),
                        decoration: BoxDecoration(color: context.surface, shape: BoxShape.circle),
                        child: CircleAvatar(
                          radius: 42,
                          backgroundColor: AppColors.brandBlue.withValues(alpha: 0.15),
                          backgroundImage: avatarImage,
                          child: _isUploadingAvatar
                              ? Container(
                                  decoration: const BoxDecoration(color: Colors.black38, shape: BoxShape.circle),
                                  alignment: Alignment.center,
                                  child: const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2.5, color: Colors.white)),
                                )
                              : (hasAvatar ? null : const Icon(Icons.person_rounded, size: 42, color: AppColors.brandBlue)),
                        ),
                      ),
                      Positioned(
                        right: 0,
                        bottom: 2,
                        child: Container(
                          padding: const EdgeInsets.all(7),
                          decoration: BoxDecoration(
                            color: AppColors.brandBlue,
                            shape: BoxShape.circle,
                            border: Border.all(color: context.surface, width: 2.5),
                          ),
                          child: const Icon(Icons.photo_camera_rounded, size: 14, color: Colors.white),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  _isUploadingAvatar || _isUploadingCover
                      ? 'Uploading… you can keep editing'
                      : (hasAvatar ? 'Tap your photo or cover to change them' : 'Add a photo so people recognise you'),
                  style: GoogleFonts.inter(fontSize: 11.5, color: context.textMuted),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildGroupContainer(
    BuildContext context, {
    required String title,
    required List<Widget> children,
    Widget? action,
  }) {
    return Container(
      decoration: BoxDecoration(
        color: context.surface,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: context.border, width: 1.0),
      ),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                title,
                style: GoogleFonts.inter(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.8,
                  color: AppColors.brandBlue,
                ),
              ),
              ?action,
            ],
          ),
          const SizedBox(height: 12),
          ...children,
        ],
      ),
    );
  }

  Widget _buildInputLabel(String label) {
    return Text(
      label,
      style: GoogleFonts.inter(
        fontSize: 10.5,
        fontWeight: FontWeight.w800,
        letterSpacing: 0.8,
        color: context.textSecondary,
      ),
    );
  }

  InputDecoration _inputDecoration(
    BuildContext context, {
    required String hint,
    String? prefixText,
    Widget? prefixIcon,
    Widget? suffixIcon,
  }) {
    return InputDecoration(
      hintText: hint,
      hintStyle: GoogleFonts.inter(fontSize: 12.5, color: context.textMuted),
      prefixText: prefixText,
      prefixStyle: GoogleFonts.inter(fontSize: 13, fontWeight: FontWeight.w700, color: AppColors.brandPink),
      prefixIcon: prefixIcon,
      suffixIcon: suffixIcon,
      filled: true,
      fillColor: context.surfaceMid,
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(AppRadius.sm),
        borderSide: BorderSide(color: context.border, width: 1.0),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(AppRadius.sm),
        borderSide: BorderSide(color: context.border, width: 1.0),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(AppRadius.sm),
        borderSide: const BorderSide(color: AppColors.brandBlue, width: 1.5),
      ),
    );
  }

  Widget _buildAccountTypeOption(
    BuildContext context, {
    required String type,
    required String label,
    required IconData icon,
    required bool isSelected,
    required VoidCallback onTap,
  }) {
    return Expanded(
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppRadius.sm),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 10),
          decoration: BoxDecoration(
            color: isSelected ? AppColors.brandBlue.withValues(alpha: 0.12) : context.surfaceMid,
            borderRadius: BorderRadius.circular(AppRadius.sm),
            border: Border.all(
              color: isSelected ? AppColors.brandBlue : context.border,
              width: isSelected ? 1.5 : 1.0,
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 20, color: isSelected ? AppColors.brandBlue : context.textSecondary),
              const SizedBox(height: 4),
              Text(
                label,
                style: GoogleFonts.inter(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: isSelected ? AppColors.brandBlue : context.textPrimary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildActionTile(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String subtitle,
    required Color accentColor,
    Widget? trailing,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(AppRadius.sm),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: context.surfaceMid,
          borderRadius: BorderRadius.circular(AppRadius.sm),
          border: Border.all(color: context.border, width: 1.0),
        ),
        child: Row(
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: accentColor.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(AppRadius.sm),
              ),
              child: Icon(icon, color: accentColor, size: 18),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: GoogleFonts.inter(fontSize: 13.0, fontWeight: FontWeight.w700, color: context.textPrimary),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: GoogleFonts.inter(fontSize: 11.0, color: context.textSecondary),
                  ),
                ],
              ),
            ),
            trailing ?? const Icon(Icons.chevron_right_rounded, size: 18, color: AppColors.brandBlue),
          ],
        ),
      ),
    );
  }

  Widget _buildBiometricsAndTour(BuildContext context) {
    return Column(
      children: [
        // Biometrics
        FutureBuilder<BiometricCapability>(
          future: ref.read(oneovaBiometricsServiceProvider).getCapabilityDetails(),
          builder: (context, snapshot) {
            final cap = snapshot.data;
            final isReady = cap?.hasEnrolledBiometrics ?? false;

            return Container(
              decoration: BoxDecoration(
                color: context.surface,
                borderRadius: BorderRadius.circular(AppRadius.md),
                border: Border.all(color: context.border, width: 1.0),
              ),
              padding: const EdgeInsets.all(14),
              child: Row(
                children: [
                  Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: AppColors.brandBlue.withValues(alpha: 0.12),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(Icons.fingerprint_rounded, color: AppColors.brandBlue, size: 20),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Hardware Passkey & Biometrics',
                          style: GoogleFonts.inter(fontSize: 13, fontWeight: FontWeight.w700, color: context.textPrimary),
                        ),
                        Text(
                          isReady ? 'Hardware Keystore active' : 'Bind fingerprint for studio actions',
                          style: GoogleFonts.inter(fontSize: 11, color: context.textSecondary),
                        ),
                      ],
                    ),
                  ),
                  TextButton(
                    onPressed: () => context.push('/settings/privacy'),
                    child: Text('Configure', style: GoogleFonts.inter(fontSize: 12, fontWeight: FontWeight.w700, color: AppColors.brandBlue)),
                  ),
                ],
              ),
            );
          },
        ),
        const SizedBox(height: 12),

        // Interactive Tour
        InkWell(
          onTap: () async {
            await ref.read(featureTourServiceProvider).resetTour();
            if (context.mounted) {
              ref.read(featureTourCurrentStepProvider.notifier).setStep(0);
              ref.read(featureTourVisibilityProvider.notifier).show();
              context.go('/hub/home');
            }
          },
          borderRadius: BorderRadius.circular(AppRadius.sm),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              color: context.surface,
              borderRadius: BorderRadius.circular(AppRadius.sm),
              border: Border.all(color: context.border, width: 1.0),
            ),
            child: Row(
              children: [
                const Icon(Icons.auto_awesome_rounded, size: 18, color: AppColors.brandPink),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'Replay Interactive Feature Tour',
                    style: GoogleFonts.inter(fontSize: 12.5, fontWeight: FontWeight.w600, color: context.textPrimary),
                  ),
                ),
                const Icon(Icons.play_circle_fill_rounded, size: 18, color: AppColors.brandPink),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
