import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart'
    show MissingPluginException, PlatformException;
import 'package:image_picker/image_picker.dart';

import 'durable_image_store.dart';
import 'local_recovery.dart';

Future<String?> pickDurableImage(ImageSource source,
    {required Future<String> Function(String) persist,
    double maxSize = 1400}) async {
  if (kIsWeb) throw UnsupportedError('Persistent images need local storage');
  final image = await ImagePicker().pickImage(
      source: source, maxWidth: maxSize, maxHeight: maxSize, imageQuality: 88);
  if (image == null) return null;
  final bytes = await image.readAsBytes();
  if (bytes.isEmpty) throw AttachmentCopyException(AttachmentIssue.invalid);
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  try {
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    descriptor.dispose();
  } on Exception catch (_, stackTrace) {
    Error.throwWithStackTrace(
        const FormatException('Could not decode image'), stackTrace);
  } finally {
    buffer.dispose();
  }
  return persist(image.path);
}

String imageAttachmentFailureMessage(Object error, ImageSource source) =>
    switch (error) {
      AttachmentCopyException() => error.message,
      PathNotFoundException() => 'This image file is missing. Choose it again.',
      PathAccessException() =>
        'Momentum cannot read this file. Check file permissions or choose another image.',
      FormatException() =>
        'This image is damaged or uses an unsupported format. Try a PNG or JPEG.',
      PlatformException(:final code)
          when const {
            'photo_access_denied',
            'photo_access_restricted',
            'camera_access_denied',
            'camera_access_restricted',
          }.contains(code) =>
        'Allow photo or camera access in device settings, then try again.',
      MissingPluginException() || UnsupportedError() => kIsWeb
          ? 'To save images, use the Android or Windows app.'
          : source == ImageSource.camera
              ? 'The camera is unavailable. Choose an image from the gallery.'
              : 'Image selection is unavailable on this device.',
      _ => localWriteMessage(
          error, 'Could not save this image. Check file access and try again.'),
    };
