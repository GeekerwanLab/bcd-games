<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
<!-- Copyright (c) 2026 GeekerwanLab -->
<!-- Madeira Converter Exception: see LICENSE-EXCEPTION.md -->

# 外置存储验收 / External storage checks

以下是待执行的验收步骤。请记录应用版本、系统版本、文件系统和每项结果。仅用测试设备、可写的 APFS 或 exFAT 测试盘及有备份的游戏副本。保持游戏、移动和下载期间的连接。

These checks are for a future device run. Record the app build, OS version, filesystem and each outcome. Use a test device, a writable APFS or exFAT test volume and backed-up game copies. Keep the drive connected during play, moves and downloads.

## 设备清单 / Device checklist

- [ ] 在「设置 › 存储 › 外置驱动器」中先取消一次文件夹选择，确认没有新增记录。再添加测试目录，记录盘符和名称。重启应用，确认 Windows 盘符和 `C:\External\<name>` 都能看到同一测试文件。\
  In **Settings › Storage › External drives**, cancel the folder picker and check that no drive was added. Add the test folder and note its letter and name. Relaunch and check that the Windows drive letter and `C:\External\<name>` show the same test file.
- [ ] 点按已连接的盘，选择「查找游戏」。确认可导入的本地样本出现在库中。若有现成的 Steam 测试库，确认其游戏也可见。\
  Select **Find games** on the connected drive and check that an eligible local sample appears in the library. If the folder also has a Steam test library, check that its games appear.
- [ ] 所有任务结束后退出应用，安全弹出测试盘。再次启动，确认显示未连接。重新接入，必要时点「重新连接」并选回同一目录。确认盘符、名称和游戏记录保留，未出现重复项。\
  Once all tasks finish, quit the app and safely eject the test drive. Relaunch and check that it appears disconnected. Plug it back in. If needed, tap **Reconnect** and pick the original folder. Check that the letter, name and game entries are preserved without duplicates.
- [ ] 在本地测试游戏的「选项 › 位置」中先取消移动，确认源文件不变。再确认移动到本机，核对文件内容和库路径，然后移回。移动成功后源副本会被删除。\
  In the local test game's **Options › Location**, cancel a move and check the source is unchanged. Confirm a move to **This device**, verify the file contents and library path, then move it back. A successful move deletes the source copy.
- [ ] 如果可以下载测试内容，将 Steam 默认安装位置设为该盘。暂停后改回本机，再继续下载，确认仍写入原盘。任务进行时尝试移除测试盘登记，确认登记保留。\
  If a test download is available, select the drive under **Steam installs**. Pause, change the default to **This device** and resume. Check that the transfer still targets the drive. Try removing its registration during the transfer and check that the drive stays registered.
- [ ] 全部任务结束后，在设置中先取消移除，再确认移除。确认登记和关联游戏从库中消失，并在「文件」中核对盘上的游戏及测试文件仍在。\
  Once idle, cancel **Remove** once, then confirm it. Check that the registration and associated library entries disappear. Verify in Files that the game and test files remain on the drive.
- [ ] 如果有旧版单目录测试库，在原盘连接时升级并连续启动两次。确认旧条目只迁移一次，工作目录仍指向同一游戏。\
  If a legacy single-folder test library is available, upgrade with the original drive connected and launch twice. Check that the old entries migrate once and their working directories still refer to the same games.

## 主机检查 / Host check

在 macOS 仓库根目录运行以下命令，使用临时目录验证路径、迁移和复制。系统书签授权与重新插拔仍需设备验收。

Run this command from the repository root on macOS to check paths, migration and copies in temporary directories. Bookmark access and reconnecting physical storage require device testing.

```sh
python3 -B tests/host/check-external-storage.py --require-swift
```

## 来源 / Credits

多盘支持来自 willfaust/Madeira #464（Connor Gow、intraducine 和 David Brookes，安全检查源自 #235）。#501 由 Jelly-RayTian 贡献，#536 由 alantangok 贡献。BCD 的旧版单目录外置 SSD 支持来自 Pardoxum 的 thebcd69/bcd-games#12。

Multiple-drive support comes from willfaust/Madeira #464 by Connor Gow, intraducine and David Brookes, with safeguards adapted from #235. Jelly-RayTian contributed #501 and alantangok contributed #536. Pardoxum contributed BCD's earlier single-folder External SSD support in thebcd69/bcd-games#12.

[署名记录 / Attribution](../THIRD-PARTY-NOTICES.md) · [驱动器 / Drives](../app/Madeira/ExternalDrives.swift) · [存储检查 / Storage checks](../app/Madeira/ExternalStorage.swift)
