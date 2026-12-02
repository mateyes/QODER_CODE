# QODER_CODE

本仓库自动收录 Qoder 生成的文件。

- 本地目录：`C:\Users\ZhouYuan\Documents\Qoder`
- 自动推送：Qoder Stop Hook（`~/.qoder-cn/hooks/qoder-git-sync.sh`）在每轮任务结束后自动提交并推送有变更的文件
- 同步日志：`~/.qoder-cn/logs/qoder-git-sync.log`


- 必须重启 Qoder 后 Hook 才会加载（Qoder 不支持 Hook 热加载）。
- 同步范围是 `Documents\Qoder` 下所有会话工作区；如果你在其他磁盘/目录打开项目，那些文件不在范围内，需要可再扩展。
- 该仓库是公开的，生成的文件会公开可见；如需私有请告诉我，我帮你改配置。
- 手动触发一次同步：`bash ~/.qoder-cn/hooks/qoder-git-sync.sh`。


