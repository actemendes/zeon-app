import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:fpdart/fpdart.dart';
import 'package:zeon/core/http_client/dio_http_client.dart';
import 'package:zeon/core/model/constants.dart';
import 'package:zeon/core/model/environment.dart';
import 'package:zeon/core/utils/exception_handler.dart';
import 'package:zeon/features/app_update/data/github_release_parser.dart';
import 'package:zeon/features/app_update/model/app_update_failure.dart';
import 'package:zeon/features/app_update/model/remote_version_entity.dart';
import 'package:zeon/utils/utils.dart';

abstract interface class AppUpdateRepository {
  /// Null when the catalog has no release for this platform.
  TaskEither<AppUpdateFailure, RemoteVersionEntity?> getLatestVersion({
    bool includePreReleases = false,
    Release release = Release.general,
  });
}

class AppUpdateRepositoryImpl with ExceptionHandler, InfraLogger implements AppUpdateRepository {
  AppUpdateRepositoryImpl({required this.httpClient});

  final DioHttpClient httpClient;

  @override
  TaskEither<AppUpdateFailure, RemoteVersionEntity?> getLatestVersion({
    bool includePreReleases = false,
    Release release = Release.general,
  }) {
    return exceptionHandler(() async {
      if (!release.allowCustomUpdateChecker) {
        throw Exception("custom update checkers are not supported");
      }
      // ZEON hosts the release catalog; its wire format retains the existing
      // release parser contract without making any requests to GitHub.
      final response = await httpClient.get<dynamic>(Constants.appReleasesApiUrl);
      if (response.statusCode != 200 || response.data == null) {
        loggy.warning("failed to fetch latest version info");
        return left(AppUpdateFailure.unexpected("failed to fetch latest version info: status=${response.statusCode}"));
      }

      final dynamic raw = response.data;
      final List<dynamic> releaseList;
      if (raw is List) {
        releaseList = raw;
      } else if (raw is String) {
        final decoded = jsonDecode(raw);
        if (decoded is! List) {
          loggy.warning("invalid releases payload type after decode: [${decoded.runtimeType}]");
          return left(
            AppUpdateFailure.unexpected("invalid releases payload type after decode: ${decoded.runtimeType}"),
          );
        }
        releaseList = decoded;
      } else {
        loggy.warning("invalid releases payload type: [${raw.runtimeType}]");
        return left(AppUpdateFailure.unexpected("invalid releases payload type: ${raw.runtimeType}"));
      }

      if (releaseList.isEmpty) {
        loggy.warning("no releases found in repository");
        return left(const AppUpdateFailure.unexpected("no releases found in repository"));
      }

      final published = releaseList
          .cast<Map<String, dynamic>>()
          .where((release) => defaultTargetPlatform != TargetPlatform.linux || GithubReleaseParser.hasLinuxAsset(release))
          .toList();
      if (published.isEmpty) return right(null);
      final releases = published.map(GithubReleaseParser.parse).toList();
      late RemoteVersionEntity latest;
      if (includePreReleases) {
        latest = releases.first;
      } else {
        latest = releases.firstWhere((e) => !e.preRelease, orElse: () => releases.first);
      }
      return right(latest);
    }, AppUpdateFailure.unexpected);
  }
}
