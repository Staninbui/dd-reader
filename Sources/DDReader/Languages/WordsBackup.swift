// Automatic daily backup and restore UI.
extension LanguageTable {
    static let backup = #"""
        最近备份：{0}
        繁 最近備份：{0}
        en Last backup: {0}
        ja 前回のバックアップ：{0}

        最近备份：尚未备份
        繁 最近備份：尚未備份
        en Last backup: Never
        ja 前回のバックアップ：なし

        打开备份文件夹
        繁 開啟備份檔案夾
        en Open Backup Folder
        ja バックアップフォルダを開く

        备份与恢复…
        繁 備份與還原…
        en Backups & Restore…
        ja バックアップと復元…

        自动备份与恢复
        繁 自動備份與還原
        en Backups & Restore
        ja 自動バックアップと復元

        每天第一次改动数据前自动备份笔记、生词本、术语表、阅读进度和书库，不含 API key、Notion 令牌和 PDF 原文件。
        繁 每天第一次改動資料前自動備份筆記、生詞本、術語表、閱讀進度和書庫，不含 API key、Notion 權杖和 PDF 原檔案。
        en Automatically backs up notes, vocabulary, glossaries, reading history, and library before the first change each day. Excludes API keys, Notion tokens, and PDFs.
        ja 毎日最初の変更前にメモ、単語帳、用語集、読書履歴、ライブラリを自動バックアップします。APIキー、Notionトークン、PDF本体は含まれません。

        恢复选中备份…
        繁 還原所選備份…
        en Restore Selected Backup…
        ja 選択したバックアップから復元…

        每日备份
        繁 每日備份
        en Daily backup
        ja 日次バックアップ

        每周保留
        繁 每週保留
        en Weekly backup
        ja 週次バックアップ

        恢复前备份
        繁 還原前備份
        en Pre-restore snapshot
        ja 復元前のスナップショット

        还没有备份。修改笔记或生词后会自动创建今天的备份。
        繁 還沒有備份。修改筆記或生詞後會自動建立今天的備份。
        en No backups yet. Today's backup will be created automatically before your first edit.
        ja バックアップはまだありません。メモや単語を変更すると自動的に作成されます。

        {0} 条笔记 · {1} 个生词 · {2} 条术语 · {3} 本书
        繁 {0} 條筆記 · {1} 個生詞 · {2} 條術語 · {3} 本書
        en {0} notes · {1} words · {2} terms · {3} books
        ja {0} 件のメモ · {1} 語 · {2} 件の用語 · {3} 冊

        要恢复到「{0}」吗？
        繁 要還原到「{0}」嗎？
        en Restore from “{0}”?
        ja 「{0}」の状態に復元しますか？

        恢复前会先把当前数据另存一份备份，再把笔记、生词本、术语表、阅读进度和书库恢复到所选日期。
        繁 還原前會先把目前資料另存一份備份，再把筆記、生詞本、術語表、閱讀進度和書庫還原到所選日期。
        en Your current data will be saved as a pre-restore backup first, then notes, vocabulary, glossaries, history, and library will revert to the selected date.
        ja 復元前に現在のデータを別フォルダに保存してから、メモ、単語帳、用語集、読書履歴、ライブラリを選択した日付に戻します。

        恢复
        繁 還原
        en Restore
        ja 復元

        已恢复到「{0}」，恢复前的数据已另存
        繁 已還原到「{0}」，還原前的資料已另存
        en Restored to “{0}”. Previous data was saved separately.
        ja 「{0}」に復元しました（復元前のデータも保存済み）

        自动备份失败，请检查备份文件夹权限或磁盘空间（正常阅读和笔记不受影响）
        繁 自動備份失敗，請檢查備份檔案夾權限或磁碟空間（正常閱讀和筆記不受影響）
        en Automatic backup failed. Check backup folder permissions or disk space (reading and notes are unaffected).
        ja 自動バックアップに失敗しました。フォルダの権限や空き容量を確認してください（閲覧やメモには影響しません）。

        无法打开备份文件夹，请检查文件夹权限。
        繁 無法開啟備份檔案夾，請檢查檔案夾權限。
        en Couldn't open the backup folder. Check folder permissions.
        ja バックアップフォルダを開けませんでした。アクセス権を確認してください。

        恢复失败，当前数据未被改动。请检查备份文件夹权限或磁盘空间。
        繁 還原失敗，目前資料未被改動。請檢查備份檔案夾權限或磁碟空間。
        en Restore failed and current data was left unchanged. Check folder permissions or disk space.
        ja 復元に失敗しました（現在のデータは変更されていません）。アクセス権や空き容量を確認してください。

        恢复失败，已回退到恢复前的数据。请检查文件权限或磁盘空间。
        繁 還原失敗，已回退到還原前的資料。請檢查檔案權限或磁碟空間。
        en Restore failed and your previous data was restored. Check file permissions or disk space.
        ja 復元に失敗したため、復元前のデータに戻しました。アクセス権や空き容量を確認してください。

        恢复中途失败，部分文件未能回退，已停止写入以保护数据。恢复前的备份已保存在「{0}」，请检查磁盘空间或文件权限后在「备份与恢复」中处理。
        繁 還原中途失敗，部分檔案未能回退，已停止寫入以保護資料。還原前的備份已儲存在「{0}」，請檢查磁碟空間或檔案權限後在「備份與還原」中處理。
        en Restore failed mid-way and some files could not be rolled back. Writing is stopped to protect your data. Your pre-restore backup is saved in “{0}”. Check disk space or permissions and resolve it in Backups & Restore.
        ja 復元の途中で失敗し、一部のファイルを元に戻せなかったため、データ保護のため書き込みを停止しました。復元前のバックアップは「{0}」に保存されています。空き容量や権限を確認のうえ、「バックアップと復元」から対処してください。

        恢复中途失败，部分文件未能完成，已停止写入以保护数据。请检查磁盘空间或文件权限后，在「备份与恢复」中从「恢复前备份」恢复。
        繁 還原中途失敗，部分檔案未能完成，已停止寫入以保護資料。請檢查磁碟空間或檔案權限後，在「備份與還原」中從「還原前備份」還原。
        en Restore failed mid-way and could not finish. Writing is stopped to protect your data. Check disk space or permissions, then restore from a pre-restore snapshot in Backups & Restore.
        ja 復元の途中で失敗し完了できなかったため、データ保護のため書き込みを停止しました。空き容量や権限を確認のうえ、「バックアップと復元」で復元前のスナップショットから復元してください。

        上次恢复未能完成，已停止写入以保护数据。恢复前的备份已保存在「{0}」，请检查文件权限或磁盘空间后在「备份与恢复」中处理。
        繁 上次還原未能完成，已停止寫入以保護資料。還原前的備份已儲存在「{0}」，請檢查檔案權限或磁碟空間後在「備份與還原」中處理。
        en The previous restore did not finish, so writing is stopped to protect your data. Your pre-restore backup is saved in “{0}”. Check file permissions or disk space and resolve it in Backups & Restore.
        ja 前回の復元が完了していないため、データ保護のため書き込みを停止しました。復元前のバックアップは「{0}」に保存されています。権限や空き容量を確認のうえ、「バックアップと復元」から対処してください。

        上次恢复未能完成，已停止写入以保护数据。请检查文件权限或磁盘空间后，在「备份与恢复」中重新恢复。
        繁 上次還原未能完成，已停止寫入以保護資料。請檢查檔案權限或磁碟空間後，在「備份與還原」中重新還原。
        en The previous restore did not finish, so writing is stopped to protect your data. Check file permissions or disk space, then restore again in Backups & Restore.
        ja 前回の復元が完了していないため、データ保護のため書き込みを停止しました。権限や空き容量を確認のうえ、「バックアップと復元」から再度復元してください。
        """#
}
