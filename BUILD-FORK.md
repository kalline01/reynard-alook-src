# 在 GitHub 上直接编译（不用本地 Xcode）

仓库里已经改好源码、Gecko 补丁、打包脚本，并新增了一个手动触发的工作流：`.github/workflows/build-fork.yml`（Actions 里显示为 **Build IPA (manual)**）。

## 一、准备工作

1. GitHub 账号，新建一个仓库：**建议选 Public**（公开仓库的 Actions macOS 机器免费且不计分钟数；私有仓库按 10 倍扣 macOS 分钟，Gecko 编译会被扣爆）。
2. 把本压缩包解压后的所有内容推到这个仓库（压缩包里没有 `.git`，直接当新仓库初始化）：

```bash
cd reynard-src   # 解压出来的目录
git init -b main
git config user.name "你的名字"        # 只在这台机器第一次用 git 时需要
git config user.email "you@example.com"
git add -A
# 把 Gecko 子模块指针（gitlink）写进仓库，CI 的 update-gecko.sh 靠它去拉 Firefox 162 源码
git update-index --add --cacheinfo 160000,240969af5975604545e2a230c17bcb3868808f45,engine/firefox
git commit -m "Reynard fork with Alook-like tweaks"
git remote add origin https://github.com/<你的用户名>/<仓库名>.git
git push -u origin main
```

> 关键就是那行 `git update-index --add --cacheinfo ... engine/firefox`：压缩包里没有 `.git`，不写这一行的话仓库里就没有子模块登记，CI 会在 `Check out Gecko release` 这一步报 "Missing submodule engine/firefox"。

## 二、触发编译

仓库页面 → **Actions** → 左侧点 **Build IPA (manual)** → 右上 **Run workflow** → 表单里 `runner` 默认已选 **macos-26**、`xcode_version` 默认 **26.6**（不要再选 `xcode-27`，那台镜像 GitHub 连续两次分配不到机器）→ 绿色按钮 **Run workflow**。

流程：
- `Build Gecko (1/3)` → `(2/3)` → `(3/3)`：编译 Gecko 内核（会把我们的键盘光标补丁 `patches/**` 自动打进去）。每段最多跑约 5 小时 15 分，没编完会自动存 checkpoint 缓存，下一段接着编；第 3 段不限时直到编完。
- `Package Reynard.ipa and Reynard-TrollStore.tipa`：用编好的 Gecko 打 ipa，跑 `slim-ipa.sh` 生成瘦身版，然后上传 Artifacts。

整条流水线第一次大约需要 3~6 小时（看缓存命中）；运行页面上各 job 的状态可以实时看。

## 三、下载产物

本次运行页面的 **Artifacts** 区下载：

| 产物 | 用途 |
|---|---|
| `Reynard-TrollStore-slim.tipa` | **巨魔安装用这个**，已 strip XUL 符号、删多余语言/断词词典/devtools，比原版小三成左右 |
| `Reynard-TrollStore.tipa` | 未瘦身的巨魔包 |
| `Reynard.ipa` | 普通未签名 ipa |

安装：把 `.tipa` 隔空投送/传到手机，用 TrollStore 打开安装。

## 四、如果跑不起来

- **`runs-on: xcode-27` 找不到 runner**：把 `.github/workflows/build-gecko.yml` 和 `.github/workflows/build-app.yml` 里的 `runs-on: xcode-27` 改成 `macos-26`，并把 `setup-xcode` 步骤里的 `xcode-version: '27.2'` 改成 `'26.4'`（或直接删掉 setup-xcode 那两步，用镜像默认 Xcode）。
- **第 1/2/3 段里某段检查点缓存失败**（提示找不到 cache）：Actions 的 cache 总量 10 GB，被别的缓存挤掉时会出现。重新点一次 Run workflow 即可从头编（第一次基本一次过；后续改代码重编也会很快命中）。
- **`Check out Gecko release` 报 Missing submodule engine/firefox**：就是上面那行 `git update-index --add --cacheinfo 160000,240969af5975604545e2a230c17bcb3868808f45,engine/firefox` 没执行，补执行后 commit + push 再跑。
- **`Check out Gecko release` 报 `fatal: couldn't find remote ref refs/tags/FIREFOX_162_0_2_RELEASE`**：原因是仓库里的 `engine/firefox` 没有登记成子模块（用 GitHub 网页上传文件建的仓库会变成带 `.gitkeep` 的普通目录），`git submodule update` 静默空跑，后面的 `git fetch` 落到你自己仓库的 origin 上，自然找不到 Firefox 的 tag。新版 `tools/development/update-gecko.sh` 两种形态都兼容（检测到不是 gitlink 就直接 `git init` + 从 `mozilla-firefox/firefox` 浅拉该 tag），把 `tools/development/update-gecko.sh`、`tools/development/apply-patches.sh` 覆盖进仓库即可；本地命令行也可以用 `git rm -r --cached engine/firefox && rm -rf engine/firefox && git update-index --add --cacheinfo 160000,240969af5975604545e2a230c17bcb3868808f45,engine/firefox && git commit && git push` 把它补成真 gitlink。
- **`macos-26` 任务显示 Queued / Waiting for a runner 十几分钟**：正常，我的这次是 16:24 入队、16:29、16:34 各重试一次，第 10 分钟才拿到机器，然后正常开跑。等就行，别点取消。
- **`Apply Gecko patches` 失败**：说明 `engine/release.txt` 的 Firefox 版本或某补丁和上游有冲突，看该步日志里报的补丁文件名，交给维护者改 `patches/` 下对应补丁。
- **`Build Gecko (1/3)` 显示灰色感叹号、点开只看得到 `The job was not acquired by Runner of type hosted even after multiple attempts` + `Internal server error. Correlation ID: ...`**：这是 GitHub 平台侧的托管机分配失败，不是代码或工作流问题（任务一步都没跑，所以连日志档案都是空 zip）。`xcode-27` 那台镜像已连续两次出现此问题，所以 `runner` 默认已改成 **macos-26**（正式 GA 镜像，自带 Xcode 26.6）。不要改回 `xcode-27`。
- **不要手动取消正在跑的 `Build Gecko (x/3)` 任务**：哪怕某一步十几分钟没有任何新输出（`Check out Gecko release` 拉 Firefox 源码、`Compile Gecko` 编译阶段都可能很久不出声），也等它自己跑完或超时。手动点 Cancel 会让整次运行直接失败，**并且不会产出任何 ipa**。如果确实要中止，请在运行页点 "Cancel workflow"，然后重新 Run workflow 从头来。
- **只上传/查看 app 任务（`Package Reynard.ipa ...`）的日志没用**：真正的编译在 `Build Gecko (1/3)` 这个 job 里。它失败或被取消时，请打开该 job 页面 → 右上齿轮 → **Download log archive**，把那个 zip 发出来，里面才有失败原因。
- **app 任务报 `Failed to restore cache entry ... gecko-dist-...`**：说明 Gecko 还没编完/没成功，dist 缓存不存在，这是上游症状不是原因，回到上面看 `Build Gecko (1/3)` 的状态。

## 五、改代码后重编

改完文件 `git commit && git push`，再到 Actions → Build IPA (manual) → Run workflow。不用改任何工作流文件。
