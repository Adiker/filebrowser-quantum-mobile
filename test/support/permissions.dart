import 'package:filebrowser_mobile/src/api/models.dart';

FbUser testUser({
  String username = 'u',
  bool create = true,
  bool modify = true,
  bool delete = true,
  bool download = true,
  bool share = true,
}) => FbUser(
  username: username,
  permissions: FbPermissions(
    view: true,
    create: create,
    modify: modify,
    delete: delete,
    download: download,
    share: share,
  ),
);
