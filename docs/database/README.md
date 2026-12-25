# EX_Musica 数据库详细设计 · 设计稿 8

依据 [总体设计 v0.21](../design.md)。已确认整数 ID 与永久 UUID、统一对象登记、核心实体软删除及检索证据分层保存。歌词和时间轴只保留最终外置 LRC。本稿用于核对业务约束和估算磁盘，尚未作为正式迁移发布。[核心库 DDL](core.sql) 和 [缓存库 DDL](cache.sql) 给出各列的类型、默认值、空值、主外键、索引及触发器。核心库 `user_version=7`，缓存库仍为 1。脚本只用于新空库，已有草案库不能直接重跑。旧数据迁移时须复核发行身份，保留原始字段及审核决定，不得将未知版本批量标为已确认。后续采用 SQLAlchemy 2 和 Alembic 维护版本。

**建议继续使用 SQLite。** 单机保留一个需要可靠备份的 `musica.db`，一个可清空重建的 `cache.db`。先不建第三个运行库。约 3,000 张专辑、5 万条收录的模拟结果为核心库 134 MiB、缓存库 105 MiB。长期磁盘规划优先考虑多代快照及原件暂存。

## 1. 哪些数据必须分开

以一首分别收录在单曲盘和精选集里的歌为例。单曲盘同时收藏 CD 规格和高解析两份，精选集另有一轨 Live。

| 对象 | 数量 | 例子 |
| --- | ---: | --- |
| 歌曲 songs | 1 | 作曲、作词及原曲信息可共用 |
| 录音 recordings | 2 | 原版与 Live，分别判断歌词、实际演唱及作品用途 |
| 发行版本 releases | 2 | 假设单曲的两份音频均来自同一已核实发行版 |
| 收录 tracks | 3 | 单曲原版、精选集原版、精选集 Live，各有独立曲序与标签署名 |
| 收藏副本 copies | 3 | 单曲两份与精选集一份 |
| 持有曲目 copy_tracks | 4 | 原版三条、Live 一条。若精选集为整轨，它的两条共用一个文件 |

检索展示四条，普通歌单默认按已确认录音择一得到两条。选择全部保留则仍为四条。若只有原版用于动画 OP，按这部作品检索得到三条，择一得到一条。发现另一份音频实际来自独立数字发行时，只调整对应的发行及收录映射。手动歌单、歌词与审核引用一起迁移并核对。

```mermaid
erDiagram
    release_groups ||--o{ releases : editions
    releases ||--o{ media : discs
    media ||--o{ tracks : positions
    songs o|--o{ recordings : versions
    recordings o|--o{ tracks : appearances
    recordings ||--o{ work_usages : used_as
    works ||--o{ work_usages : uses
    releases ||--o{ release_events : dates
    releases ||--o{ copies : owned
    batches ||--o{ plans : groups
    batches ||--o{ archive_runs : submits
    archive_runs ||--|{ archive_run_items : contains
    plans ||--o| archive_run_items : freezes
    batches o|--o{ ui_workspaces : resumes
    objects ||--o{ review_edits : edits
    objects ||--o{ review_holds : defers
    plans ||--o| match_assessments : assesses
    match_assessments ||--o{ match_evidence : weighs
    sources o|--o{ evidence : supplies
    evidence ||--o{ evidence_archives : selected
    evidence ||--o{ candidate_evidence : supports_or_disputes
    candidates ||--o{ candidate_evidence : cites
    ai_providers ||--o{ ai_runs : handles
    jobs ||--o{ ai_runs : model_calls
    jobs ||--o{ job_deps : depends
    jobs ||--o{ job_attempts : dispatches
    job_attempts ||--o{ job_checkpoints : saves
    job_attempts ||--o{ resource_leases : reserves
    job_attempts o|--o{ scheduler_events : reports
    ai_runs o|--o{ candidates : proposes
    match_assessments ||--o{ track_matches : maps
    libraries ||--o{ copies : stores
    copies ||--o{ copy_preferences : preferred
    copies ||--o{ maintenance_plans : maintains
    maintenance_plans o|--o{ operations : executes
    copy_tracks ||--o{ track_provenance : history
    copies ||--o{ external_changes : detects
    audio ||--o{ file_overrides : overrides
    copies ||--o{ files : includes
    files ||--o| audio : parameters
    copies ||--o{ copy_tracks : owns
    tracks ||--o{ copy_tracks : instances
    audio ||--o{ copy_tracks : segments
    copy_tracks ||--o| quality_assessments : evaluates
    quality_profiles o|--o{ playlists : ranks
    playlists ||--o{ playlist_items : orders
    copy_tracks ||--o{ playlist_items : plays
    playlists ||--o{ playlist_overrides : preserves
    playlists ||--o{ playlist_dependencies : watches
    playlists o|--o{ playlist_exports : generates
    copy_tracks ||--o| track_lrc : accompanies
    files ||--o| track_lrc : external
```

发行组未知时允许暂缺。仅据标题不能确认相同歌曲，录音和歌曲外键允许待定。已知官方曲目可先建收录，缺文件时保留空缺。文件曾经存在、后来丢失则保留映射和校验基线。

## 2. 核心库的 86 张表

### 2.1 公共身份与发行资料

| 表 | 关键字段 | 设计与约束 |
| --- | --- | --- |
| objects | id, uuid, kind, revision, created_ms, retired_ms | 统一登记可独立引用的业务对象。内部整数主键、16 字节永久 UUID 唯一。业务子表复用 id，触发器检查类型。软删除保留历史引用。 |
| libraries | name, root, last_scan_ms | 根目录可离线、重绑。多个音乐库分别有 UUID。 |
| release_groups | title, original_date | 聚合初回、通常、再版及数字版。原始发行日期保留已知精度。 |
| releases | group_id, identity_status, title, album_artist, release_date, edition, media, catalog_no, barcode, label, country, release_type, event_name, expected_discs | 每版一行。专辑名、完整署名照录官方原文。品番、条码可空、可重复。仅确认数字发行才用 Digital Media。 |
| release_events | release_id, ordinal, kind, event_date, name, region, source_id | 分开记录首发、实体、数字、委托销售与再次销售。按日期精度保留，名称或日期至少一项已知。 |
| media | release_id, disc_no, subtitle, catalog_no, expected_tracks | 复合主键为发行版和碟号。整套与单碟品番分开，允许数字版使用逻辑第 1 碟。 |
| songs | title, original_date | 歌曲本体，关联作词、作曲及同人改编来源。 |
| recordings | song_id, mix, duration_ms, isrc, vocal_state | 录音及版本。演唱、纯伴奏、对白、未知分开。ISRC 只辅助匹配。 |
| tracks | release_id, disc_no, track_no, recording_id, title, artist_credit, duration_ms | 同版同碟曲序唯一，允许 00 前置轨。发行署名与实际演唱分开。 |
| external_ids | target, namespace, value | 按机构及对象类型划分命名空间，支持反查，避免同一外部编号在错误层次合并实体。 |
| attributes | target, field, ordinal, value | 多值风格、语言、版本及歌曲分类。按字段排序并去除相同值。 |

子表与 objects 同事务创建，显式传入 id。外部引用一律用 UUID，关系行可由所属 UUID 和复合键定位。时间戳统一为 UTC 毫秒，歌词时间相对曲首。日历日期按 YYYY、YYYY-MM、YYYY-MM-DD 保留精度，应用校验真实日期。JSON 中引用实体也用 UUID。数据库不设译名列，检索规范化文本只留在缓存。

### 2.2 持有内容与文件

| 表 | 关键字段 | 设计与约束 |
| --- | --- | --- |
| copies | library_id, release_id, rel_dir, path_key, source, spec, split_policy, sidecar_revision, incomplete_accepted | 库内目录键唯一，规格可重复。整轨策略支持跟随默认、分轨长期留原件、保持整轨、跳过。 |
| files | copy_id, rel_path, path_key, kind, bytes, mtime_ms, sha256, state, verified_ms | 副本内相对路径键唯一。音频、CUE、LRC、主封面、附件及元数据文件分型。一个副本至多一个主封面。 |
| audio | file_id, codec, sample_rate, bits, channels, layout, sample_count, bitrate, rate_mode, pcm_hash, hash_profile, original_codec, compression | 文件一对一技术扩展。文件哈希与解码 PCM 哈希分开，同一算法及格式约定才能比较。两者均不唯一。 |
| copy_tracks | copy_id, track_id, release_id, file_id, start_sample, end_sample, cue_file_id, subsong, segment_hash | 每份副本每条收录至多一个播放定位。复合外键保证发行、文件、CUE 同属对应对象。每声道采样区间左闭右开，禁止重叠与越界。 |
| tag_snapshots | file_id, revision, tags_json, captured_ms | 每次写入保留对照所需的原始字段、多值顺序及未知标签。大图片、内嵌歌词等只记指纹和原件引用，改签时从原件读取并核验。 |

单曲文件映射全长区间。整轨可有多个区间，应用检查边界连续、首尾完整及 INDEX 01 规则。分轨后输出映射改为各文件全长，原整轨切分依据保留在操作清单。Windows 路径键由应用根据目标卷规则统一分隔符和大小写，在整个库预检嵌套目录、路径越界及重名。目录按年、月、专辑生成。附件只进入清单。侧车文件不递归记录自己的内容哈希。

同发行版先用 `copies(release_id,spec)` 筛选，再逐曲核对实测技术参数。相同规格在提交前暂停并请求选择，缺轨或参数不足时显示待核实。PCM 全相同才另示内容一致。候选重复、相同录音、相同文件都不自动删档或改成硬链接。

### 2.3 人物、企划与用途

| 表 | 关键字段 | 设计与约束 |
| --- | --- | --- |
| entities | kind, name, disambiguation | 真人、角色、组合、社团，同名允许并存。 |
| identities | entity_id, official_name, note | 同一实体的其他官方活动名义。实际署名仍按每次发行保存。 |
| franchises | name, kind | 系列和子企划可有多个上级。 |
| works | title, kind, premiere | 各季、各游戏、剧场版分别建档。 |
| links | src, dst, kind, scope_work, role, language, valid_from, valid_to, status | 有方向的关系，按端点、类型、范围及起始日去重。企划包含和子组合分别禁止已确认环路。 |
| credits | target, entity_id, role, ordinal, credited_as, character_id, status | 同一目标同一职责按序排列。发行版记专辑艺术家，收录记署名，歌曲记词曲，录音记实际参与者。角色与声优可逐对记录。 |
| work_usages | recording_id, work_id, usage, number, episodes, status | 录音与作品多对多。OP2 拆成 OP 和 2，集数作为适用范围，按同一行生成 WORK_USAGE。 |

**关系方向约定**

| kind | 起点 → 终点 | 适用范围 |
| --- | --- | --- |
| contains / subunit | 上级企划 → 下级企划，母组合 → 子组合 | 仅沿确认的同类边递归 |
| member | 组合 → 人物或角色 | 允许变动，不能推出实际演唱 |
| voice / singing_voice / performance | 人物 → 角色 | 分配音、歌唱担当、其他表演，支持作品、语言及时间范围 |
| affiliation / exclusive | 角色或组合 → 企划 | 专属关系需单独确认 |
| work_project / song_project / recording_project | 作品、歌曲或具体录音 → 企划 | 自动归属优先落到具体录音，保存依据，避免其他翻唱继承 |
| adaptation / sequel / collaboration | 改编作 → 原作，续作 → 前作，合作双方 | 只展示直接关系，合作按 UUID 固定存储方向 |
| arranged_from / original_work | 改编歌曲 → 原曲或原作 | 原曲署名单独读取 |

角色歌和企划专属组合、子组合的原创歌曲按已确认路径自动归入企划。声优个人歌曲默认独立。查声优演唱只走已确认的录音 vocal 署名。查作品只走 work_usages。多路径命中按副本与收录去重，保留命中依据。除层级端点外，其余关系类型、署名职责和有效范围由应用按上表校验。关系同样拥有 UUID，证据、审核与撤销都能绑定到具体关系。

### 2.4 来源、审核与屏蔽

| 表 | 关键字段 | 设计与约束 |
| --- | --- | --- |
| source_profiles | provider, kind, grade, enabled | 实际信息来源的基础等级 S～E 及启用状态，停用保留历史。 |
| source_field_policies | provider, field, grade, policy_revision | 按字段覆盖来源优先级，变更保留修订依据。 |
| evidence | uuid, source_id, input_id, file_id, field, scope, locator, method, observed_ms, content_hash, grade, upstream_key, summary, verification | 已定位的字段观察。网页条目、导入文件和正式文件三选一，保留适用范围、当时等级、摘要及核实状态。 |
| evidence_origins | evidence_id, upstream_id, relation | 下游指向上游，区分引用、转载、派生及疑似同源。禁止自环及长环。 |
| candidate_evidence | candidate_id, evidence_id, directness, verdict, policy_revision | 同一事实对不同结论的直接性和支持、反对或中立判定分别记录。 |
| evidence_archives | uuid, library_id, evidence_id, decision_seq, rel_path, mime, bytes, sha256, saved_ms, verified_ms, state | 手动选择的网络原始资料清单，原件外置，库内同证据同哈希去重。 |
| sources | provider, item_key, url, fetched_ms | 真实平台和稳定条目键唯一，缺平台 ID 时采用规范化网址或指纹。 |
| candidates | target, domain, source_id, run_id, claim_state, payload, rationale, score, state | 保留结构化候选、必要审核证据、反证及审核状态，歌词仅留摘要与判定依据。分数限定 0～1。多个来源各留记录。 |
| field_state | target, field, source_id, candidate_id, status, locked, changed_ms | 每个字段一份当前采纳依据及锁定状态。真实值仍在相应业务表。 |
| decisions | seq, uuid, target, action, field, change_json, actor, created_ms, reverses | 追加式决定流水。记录前后值、依赖 UUID、修订号，撤销另写一条。禁止业务代码使用 REPLACE。 |
| bans | target, domain, provider, item_key, content_hash, reason, decision_seq, revoked_seq | 结果 ID 和 32 字节内容哈希至少一个非空。有效条目键唯一，解除后保留历史，允许再次屏蔽。 |

BAN 以录音为界，待定时先用收录，确认归属时在事务中迁移并合并重复的有效屏蔽，历史决定保留。限定相同目标、业务域和实际平台，条目键或规范化原词哈希任一命中即拦截。DSH 是检索通道。候选入库、缓存读取、调度、审核呈现及写文件前均检查。屏蔽同时撤下相关待审项并使执行任务失效。仅时间轴有误时保留词本重做时间轴。

### 2.5 歌词、封面、检索和播放列表

| 表 | 关键字段 | 设计与约束 |
| --- | --- | --- |
| track_lrc | copy_id, track_id, lrc_file_id, source_id, origin, text_state, timing_state, locked | 持有曲目的最终外置 LRC 映射。复合外键限制同一副本，每首至多一份，每份只能绑定一首。文件自身使用 files 的 UUID、路径和哈希。 |
| artworks | copy_id, source_id, file_id, sha256, phash, width, height, scope, status | 保留封面候选与历史来源，每副本至多一张通过的主封面。实际图片在专辑根目录 cover.jpg。 |
| search_aliases | target, alias, normalized, created_ms | 检索专用别名。每对象原始别名唯一，规范化索引允许同名多义。 |
| query_history | session_uuid, turn, parent_turn, entry, prompt, query_version, query_json, created_ms, result_count | 快速、可视化或自然语言入口。复合主键为会话与轮次，父轮必须在同一会话且更早。 |
| saved_queries | name, purpose, prompt, query_version, query_json | 独立保存音乐或维护查询。使用 saved_query 类型对象，和历史会话解耦。 |
| quality_profiles | name, preset, policy_version, policy_json | quality_profile 类型对象。预设为 balanced、spec、original、album、lyrics 或 custom，按版本保存优先级及平局规则。 |
| quality_assessments | copy_id, track_id, file_id, pcm_hash, hash_profile, start_sample, end_sample, source_quality, upsampling, effective_bits, basis_json, assessed_ms, decision_seq | 每份持有曲目至多一条现行判断。来源、升频、有效位深和依据与文件标称规格分开。 |
| playlists | name, kind, prompt, query_version, query_json, profile_id, scenario, dedup, selection_scope, dirty, result_revision, refreshed_ms | 智能歌单必须具备条件、方案、场景、去重和选择范围。固定歌单禁止这些动态字段。 |
| playlist_items | playlist_id, list_kind, owner_kind, position, copy_id, track_id, file_id, matched_track_id | 按歌单和位置唯一，允许重复引用。区分固定项与智能歌单上次结果，保留实际文件及跨版时的原命中曲目。 |
| playlist_overrides | playlist_id, owner_kind, action, scope, file_id, track_id, recording_id, song_id, position, decision_seq | 智能歌单的加入、排除、指定文件、固定位置。按范围限制引用组合，同目标的加入与排除互斥。 |
| playlist_dependencies | playlist_id, owner_kind, topic, target | 智能歌单按主题及目标订阅变化。空目标表示整个主题。支持反查和按歌单重建。 |
| playlist_exports | playlist_id, library_id, destination, path, result_revision, auto_update, state, sha256, exported_ms, last_error | 管理、临时发送、用户另存三类 M3U8。仅管理文件可自动更新，同库管理路径唯一。成功需哈希及时间。 |

**外置 LRC 为唯一正式版本**。不建词本版本、逐行歌词和精细时间轴表。数据库检查文件类型、同副本归属和审核状态，ASR、OCR 只允许人工校对通过后关联。应用在落盘前验证目标路径、实际音频、时间顺序、边界、锁定及 BAN。自动检查通过前的本地 LRC 可先仅登记在 files，保留原文件。整轨子曲目无法准确映射时停止自动写入。

外部编辑后保留原基线并标记 files.state 为 changed。常规 LRC 纠字、调轴通过校验后自动接受并锁定防覆盖，使用 external 状态区分人工校对。错配、越界、来源冲突或无法解析时保留现有文件并送审。读取以实际文件为准。改名、转码及移动时同步处理音频和 LRC，缺失时保留映射并出具报告。详细流程见[总体设计第 6.5 节](../design.md#65-外置歌词的归档与修改)。M3U8 由当前库路径重算。

**备份边界**。核心库使用字段白名单记录歌词来源、审核状态、锁定、BAN 和摘要。候选及决定 JSON、任务载荷、检查点、错误日志、标签快照、恢复包和专辑侧车禁止复制歌词正文、时间轴或可还原它们的差异。检索原始响应按缓存期限淘汰，任务所需的词本和对齐结果在暂存区交接，完成或放弃后清理。数据库恢复不重建 LRC。外部备份软件随音乐库保护实际文件。

### 2.6 导入、调度与恢复

| 表 | 关键字段 | 设计与约束 |
| --- | --- | --- |
| inboxes | uuid, root, watch, stable_seconds, import_mode | 监控目录及就绪等待，默认 120 秒。来源策略默认 inherit，另可选 conservative、standard。 |
| settings | name, value_json | 保存命名模板、默认 FLAC 压缩等级 8、模型与备份配置，以及本机快捷键、显示密度、列布局、默认导入策略、性能档及各类并发上限。凭据另存。 |
| rules | inbox_id, priority, enabled, rule_json, approval_seq | 导入目录为空时全局适用，内容含条件及动作。版本由 objects.revision 提供。 |
| batches | mode, name, origin, state, created_ms, completed_ms | 可命名的工作批次。区分旧库、监控目录、手动、维护和系统任务。模式独立于批次来源。 |
| ui_workspaces | window_key, role, batch_id, focus_id, revision, layout_version, state_json, saved_ms | 每个逻辑窗口独立保存布局和浏览进度，区分主窗、详情、对照及任务。焦点不能代表批准对象。 |
| review_edits | target, revision, base_revision, group_uuid, action, changes_json, created_ms | 按对象追加草稿差异，修订连续。一次批量修改共用操作 UUID，同一对象每次操作至多一条。 |
| review_holds | target, note, wake_on, remind_ms, created_ms, released_ms | 手动、定时或新证据提醒。一个对象至多一条有效暂缓，仅日期提醒有提醒时间。 |
| archive_runs | uuid, batch_id, item_count, created_ms, sealed_ms | 一批可多次提交。提交标识唯一，封存前核对清单数量。 |
| archive_run_items | run_id, plan_id, position, snapshot_hash, approval_seq, validation_seq | 一份归档方案只能列入一次，冻结零起始位置、方案摘要和当时的批准、验证依据。 |
| inputs | batch_id, inbox_id, path_key, rel_path, bytes, mtime_ms, sha256, archive_parent, state, original_metadata | 批次内按来源及逻辑路径唯一，解压成员键含父包路径，分卷在计划中一并引用。 |
| plans | batch_id, copy_id, release_id, target_library, target_dir, snapshot_hash, risk, state, approval_seq, validation_seq, summary_json | 每个预期副本一份方案，提交前可无 copy_id。清单摘要绑定风险、目标、缺曲及预演差异。 |
| plan_inputs | plan_id, input_id | 多对多，识别同一压缩包拆出多张专辑及共享附件。 |
| match_assessments | plan_id, release_id, identity_status, snapshot_hash, profile, algorithm, album_score, coverage, runner_up, margin, grouping_ok, tracks_ok, blockers, factors | 一方案一份判断快照。保存分组及逐曲校验结论、阻塞原因、分项和算法版本。 |
| match_evidence | plan_id, ordinal, candidate_id, evidence_id, layer | 按层引用已登记的候选与证据对，不复制事实。候选目标为当前方案，引用的输入须属于此方案。 |
| track_matches | plan_id, ordinal, release_id, input_id, segment, track_id, score, delta_ms, state | 正式写入前的一对一提案。同一输入子轨和同一官方曲目各最多使用一次。允许缺轨、额外文件及歧义。 |
| rule_hits | plan_id, rule_id, rule_revision, evidence | 保存本次命中时的规则版本及依据。 |
| operations | plan_id, maintenance_id, step, input_id, action, destination, state, result_hash, recovery_json | 导入方案与维护方案恰选一个，方案内步骤唯一。保留源、暂存、输出、备份引用、切分边界和校验结果。 |
| ai_providers | uuid, mode, adapter, config_ref, model, enabled, capabilities | 模型服务配置。默认停用，只保留逻辑配置引用，地址、凭据和会话密钥由本机管理。 |
| ai_runs | uuid, job_id, provider_id, mode, route_revision, attempt, stage, model_id, prompt_version, policy_version, input_hash, exposure, session_ref, turn, state, started_ms, finished_ms, search_count, input_tokens, output_tokens, cost_micros, currency, outcome | 一次初审或复审运行。会话引用为不可直接访问服务的本地别名。未知用量或费用留空，费用按币种的百万分之一记录。 |
| research_history | target, field, provider, query_hash, run_id, checked_ms, next_ms, result, misses | 按对象、字段和真实来源保存查询记录。仅有效无结果增加连续未命中数。 |
| jobs | batch_id, target, queue, provider_id, route_revision, task, state, dedup_key, priority, ready_ms, wait_reason, retry_after_ms, resume_policy, attempts, retries, input_revision, payload, last_error | 持久化任务。去重键包含操作、目标、输入摘要、参数、处理策略及相关模型版本。运行代次与失败重试分开。 |
| job_deps | job_id, requires, on_failure | 多对多前置条件。禁止自依赖与长环。失败时阻塞、继续非必要步骤或取消下游。 |
| job_attempts | job_id, generation, session_uuid, worker, route_revision, input_hash, gpu_generation, start_seq, started_ms, heartbeat_ms, lease_until, finished_ms, outcome, error_code | 每次领取一行，保存应用会话、输入、模型代次、用户启动决定及心跳时限。同一任务至多一个未关闭执行者。 |
| job_checkpoints | job_id, step, generation, saved_ms, data_json, artifact_ref, artifact_hash | 每任务每步骤保留最后有效检查点，引用执行代次。暂存引用与摘要必须成对。 |
| resource_leases | resource, slot, job_id, generation | 物理设备、CPU 或网络资源的并发槽位。按资源及槽位唯一，时限继承执行记录，执行结束释放。 |
| gpu_owner | slot, owner, session_uuid, generation, phase, lease_until | 仅有槽位 1，区分 text、audio，跟踪本应用的 GPU 预约。只协调 EX_Musica 请求。 |
| provider_limits | scope, max_parallel, interval_ms, failures, next_ms, cooldown_ms, budget_json | 按具体数据源或提供方配置并发、最小间隔、连续错误、下次可请求及冷却截止时间和预算。 |
| scheduler_events | session_uuid, job_id, generation, recorded_ms, kind, detail_json | 保存模式变化、暂停、故障及恢复等关键事件。可关联任务和具体执行代次。实时监控样本不落库。 |
| sync_queue | target, destination, revision, status, last_error | 每个目标及目的地保留最新待写版本，旧任务不得覆盖新版本。 |
| log_cursors | destination, exported_seq, verified_ms, error | 每个日志副本单独确认已导出序号。 |
| backups | kind, batch_id, destination, state, last_seq, created_ms, remind_ms, verified_ms, cleared_seq | 区分临时原件、长期保留原件、SQLite 和可移植恢复包。原件清理必须有人工记录。 |
| backup_files | backup_id, rel_path, original_path, bytes, sha256, verified_ms | 按备份及相对路径记录清单，原路径用于还原。 |
| retention | backup_id, policy, until_ms | 同一快照可属多个周期，所有条件到期才进入轮换，永久保留用空期限。 |
| findings | batch_id, target, code, expected, observed, detected_ms, resolved_ms | 记录缺失、改变、损坏、无法读取、缺轨等问题，未解决项单独建索引。 |

**事务与应用责任**

1. 每个连接开启外键。核心库使用 WAL，后台工作进程经统一写入服务提交短事务。扫描、网络、模型推理及转码在事务外执行。读到旧修订的任务提交前必须重核。
2. 同一方案关联的输入必须属于同一批次。预演禁止执行，保守模式全部人工确认，标准模式仅允许绿色自动执行。黄、橙先解决并复核，红色禁止提交。应用核对批准记录的目标、动作、修订及清单哈希，拒绝复用过期批准。验证及恢复批次不启动归档。共享源包的全部关联方案完成且备份验证后才可移出。
3. 数据库与文件系统不能一次共同提交。先记录步骤，再写临时文件、校验、落盘，最后在核心库同一事务中更新正式映射、基线、操作状态、决定和待同步项。中断时比对已记录哈希再续作。文件失踪或盘符离线不得清空记录，外部改动未确认前保留旧哈希。
4. 文本阶段保存检索结果与音频任务引用。仅用户手动管理 Strata，显存充足也须本次会话明确启动音频批次。校验用户决定、输入、任务代次和 GPU 代次后才能执行。应用只装卸自有音频模型，数据库租约不能替代实际显存检查。
5. 每周和每月分别保留最近 8、6 份快照，恢复包随周期快照和指定事件生成。决定流水兼作待导出日志。按各目的地游标增量写 JSONL，按 UUID 幂等重放并检查缺号。全库恢复包保存关系、证据、规则、歌单和决定，单份 `.musica.json` 只导出直接相关子集。临时原件 30 天后仅提醒。音乐文件长期备份使用外部软件，EX_Musica 保存校验基线并报告缺失。

### 2.7 分层匹配与版本未定的约束

对应[总体设计第 5.4～5.6 节](../design.md#54-专辑识别与证据)。建档先创建草案方案，逐步补齐来源、候选、拟归档发行、评估及映射。在批准、执行及最终提交时，触发器通过 `eligible_plans` 视图复检。视图只用于当下放行判断，历史决定以当时快照为准。

**发行身份**

| identity_status | 约束及用途 |
| --- | --- |
| provisional | 默认状态，专辑尚未确认。不得批准归档。仅在需要实体承载临时曲目时建立。 |
| unresolved | 专辑确定，具体发行版无法区分。必须有发行组，使用独立暂定记录承载共用曲序，保留全部真实候选。 |
| confirmed | 已确定具体发行版本。允许无品番，例如社团已确认的同人盘。 |

SQL 限制未定或暂存记录的版名、介质、条码、整套及单碟品番为空。主封面仅可标记为现有保留 `existing` 或已核实共用 `shared`，禁止新采纳 `edition` 和 `unknown`。未定版本之间不得仅凭同组互相合并。共享字段的真实性及路径、标签、封面处理由应用复核，未核实的日期及展会留空。后续定版时先构造逐曲迁移预览，连同歌单、锁定、LRC 和屏蔽关系在事务中迁移。保留旧映射和决定摘要，旧方案不自动复用。

**证据与评分**

1. `inputs.rel_path` 和 `archive_parent` 保存原目录及包层级，`original_metadata` 只记必要标签摘要和来源。`candidates.target` 绑定方案，分别记录发行组、版本、曲目及字段候选的稳定标识、适用范围和结果。保留反证及未采纳版本，材料按 UUID 导出。
2. `match_evidence.layer` 对应 grouping、album、edition、track、field。`upstream_key` 用原始公告、来源条目或同批标签生成依据的稳定键。`evidence.summary` 与 `locator` 保存核实值、定位、OCR 置信信息及反证摘要。`candidate_evidence` 表达该事实与候选的关系。程序按字段核对事件及独立来源，同源转载不得重复加权。
3. `profile` 取 commercial 或 doujin。`factors` 保存各项权重、可用性、相似度、证据索引和候选比较结果。`album_score`、`coverage`、`runner_up` 使用 0～1。次名为另一发行组，缺失时分差为 NULL。L3 不沿用 L2 评分。`track_matches.segment` 单文件默认为 0，整轨用逻辑子轨序号，备选解保存在候选中。`tracks_ok` 表示已有音轨对应可靠，缺曲另行处理。
4. `blockers` 保存尚未解决的阻塞项。应用核实原件是否完整、是否混入其他专辑、是否存在品番冲突、同规格副本、来源不明、锁定或路径冲突。物理写入前按实际输入、目标、识别状态、匹配方案、风险及算法重算摘要。新评估使用新方案，旧决定不得跨方案使用。

**授权与复核**

- 保守模式须人工确认。人工决定以方案为目标，`actor=user`，动作分别为 `approve_plan` 或 `accept_unresolved`，`change_json.snapshot` 为清单摘要的大写十六进制。缺曲等黄色项必须显式记录接受范围，应用核对决定内容。红色、尚未解决的橙色问题和有阻塞项的方案不能执行。
- 标准模式自动放行要求绿色、已采纳的专辑支持证据、匹配度至少 0.95、覆盖率至少 0.65、分差至少 0.10、完整逐曲映射，无未决问题。缺可比较次名时先人工复核。门槛为待校准初值，调整时同步更新数据库约束、算法版本和验收样本。
- 未定版本额外要求 `validation_seq` 引用该库该策略最近一次有效的用户决定 `enable_unresolved_auto`。`field` 保存策略，`change_json` 包含 `validated=true`、`algorithm` 及验收报告引用。应用核实验收记录，SQL 复查标记与算法。新授权、`disable_unresolved_auto` 或撤销使旧授权失效。保守模式仍需逐方案人工接受。单纯切换标准模式、可信度高或规则命中均不能替代授权。
- 通用规则先建停用草案，显式批准后以 `approve_rule` 决定启用，保存适用范围、条件及版本。调整规则或扩大范围需新批准。撤销时同事务停用，执行前重核当前规则版本及撤销状态。历史个案决定不会自行升级为通用规则。

### 2.8 证据复用、选择性存档与检索历史

`ai_providers` 表示由谁推理，`sources.provider` 表示事实出自哪里。DSH 或 Agent 转交同一官网时共用来源。字段采纳沿 `field_state.candidate_id → candidate_evidence → evidence` 追溯，目标通过 `candidates.target` 定位。计划之外的角色、录音、作品及用途关系可直接持有候选，无需伪造导入批次。新材料产生新证据 UUID，保留旧定位和当时的哈希。原始页面变更后更新核验状态，禁止用新内容改写旧证据。

- `upstream_key` 归入已核实的上游来源组。`evidence_origins` 保存引用路径及不确定关系。按目标、字段、范围、值和上游去重。疑似转载不作为独立来源累加。已选来源、抓取时间、适用性、直接性和反证在字段详情展示。
- 数据库约束外键、单一来源、关系环路和归档方案引用。`eligible_plans` 自动通道要求至少一条已验证、直接、非 E 级的专辑支持证据，模型候选还须属于当前已完成运行且结论为 supported。业务服务仍须验证原文定位、上下文、独立组数、人工决定及反证，完成必要二审后才能标记已采纳。模型回答本身不得登记为原始来源。
- 手工存档时由系统获取可保存的原始文件并校验，用户决定 `archive_evidence` 以音乐库为目标。`change_json.evidence` 和 `sha256` 分别为证据 UUID 与选定文件摘要的大写十六进制。写入清单前核对人工决定、范围及未撤销状态。文件路径由 UUID 生成，固定为 `.musica/evidence/<uuid十六进制>.bin`，MIME 另存。实际文件变更单独报告，保留旧基线。禁止网页脚本运行、自动存档或将歌词内容写入该目录。
- 查询历史保留索引和结果分类。应用按查询范围取最近一条，只有到期且未暂停、未 BAN 的目标入队。失败不增加未命中数，成功清零。用户的暂停、停止和不适用决定记录在 `decisions`，恢复时不得重置。缓存时限及预算详见[总体设计第 5.10 节](../design.md#510-预算重试与模型变更)。

### 2.9 三种推理接入点与任务切换

1. 设置页用 `settings` 保存默认提供方 UUID 和分任务预算。批次覆盖与单任务选择优先，提交时固化到 `jobs.provider_id`。`queue` 为 local、api、agent 时须匹配提供方类型，io 和 audio 不绑定文本模型。旧草案的 strata 队列迁移为 local。DSH 使用本地模型时计入本地并发。主力机实际模型、工具、隔离和费用能力由适配器确认。
2. 每次调用前检查启用状态、范围、预算及目标修订。运行以任务、路由修订、阶段和尝试序号唯一。`exposure` 取 local、public_metadata 或 approved_subset。后两者分别限于必要的公开字段或本次获准的资料，云端和 Agent 不得直接使用本地完整输入。外发预览和字段过滤由程序执行，SQL 不检查正文是否含敏感信息。`input_hash` 保存实际任务输入摘要，排除明文密钥。
3. 同一任务仅一个运行可处于 running 或 waiting_user。只有 Agent 可等待回复，检查点只存会话别名、轮次、临时材料引用与任务进度。回复和最终结果由程序核验请求 UUID、当前轮次、输入摘要、对象修订及权限。在同一事务内先结束运行，再写入候选与证据引用。二审使用独立会话，`stage=review`，沿用预算。完整会话、提示词及回答默认不入核心库。
4. 切换先将活跃运行置为 cancelled 或等待完成，再增大 `route_revision` 并替换队列及提供方，重新检查外发范围。原始运行上下文不可修改。`current_ai_results` 只接受当前路由、当前阶段最新一次已完成的尝试。已取消或过期运行不能产生新候选或重新采纳，历史确认不随切换清空。数据库之外的延迟回调仍须校验输入和会话身份。
5. 恢复包只导出配置别名、任务摘要和追溯关系。恢复到空库应分阶段重建历史行，运行代次、已停用提供方、已撤销决定及旧审批保留为历史。写入触发器用于在线业务，直接按表顺序重放历史行可能被拒绝。正式恢复器需在隔离库中导入历史、安装触发器并验证完整性，禁止恢复旧外部连接或重发计费请求。

### 2.10 归档后维护与外部修改

对应[总体设计第 4.8～4.11 节](../design.md#48-副本升级首选项与移除)。新建维护方案须先登记 `objects.kind=maintenance`，与首次归档的 `plans` 分开，复用批次、决定流水、文件步骤、备份清单与同步队列。

| 表 | 关键字段 | 设计与约束 |
| --- | --- | --- |
| copy_preferences | release_id, copy_id, track_id, decision_seq | track_id 为空时每版一个专辑首选。非空时每条收录最多一个单曲首选，必须属于相同发行且实际持有。 |
| copy_relations | old_copy, new_copy, relation, mastering, status, evidence_json, decision_seq | 备选、升级及替换有方向，禁止自指。母带状态独立记录，确认替换关系需决定引用。 |
| track_provenance | copy_id, track_id, revision, file_id, input_id, maintenance_id, source, event, source_hash, recorded_ms | 每份持有曲目的来源按修订追加，记录首次导入、补齐、替换及还原。保留旧文件身份及来源摘要。 |
| file_overrides | file_id, field, values_json, decision_seq, changed_ms | 限音频文件，同一文件和标签键唯一，保留有序数组。空数组表示明确隐藏该字段，解除覆盖才恢复默认。 |
| external_changes | uuid, copy_id, file_id, base_revision, db_revision, detected_ms, kind, observed_hash, audio_check, diff_json, state, decision_seq | 文件可空以表示整份收藏移动或失踪。文件与快照复合外键防止跨副本绑定。待审、冲突、暂缓项单独建索引。 |
| maintenance_plans | id, batch_id, copy_id, release_id, track_id, input_id, action, snapshot_hash, scope_json, blocked, match_result, overlap, approval_seq, backup_id, state | 按轨或整份副本维护。清单、输入、动作及匹配结论固定，变化时旧方案失效，重新生成预览。 |

**补全与副本管理**

- 将官方 `tracks` 与指定副本的 `copy_tracks` 左连接。无映射且清单可信才允许 fill。已有映射但文件缺失时走 restore。每个补位一条方案，整碟使用同批次，`scope_json` 记录源子轨、实测规格、证据、母带、受影响路径和依赖项。审批前和执行前均检查空位，唯一索引阻止重复占位。成功落盘后同事务登记文件、映射、来源并更新方案为 committed。
- 自动补入须同时满足标准模式、版本 confirmed、`verified_match=1`、`same_spec`、无重叠、无阻塞及无未决移动、缺失、内容替换等异常。应用逐曲验证真实录音、来源、技术参数及边界，不能仅凭目录后缀设置匹配标记。整份重叠、混合规格或版本未定须人工处理，禁止用多个小方案规避整份审核。
- `copy_preferences` 仅影响选曲。应用排除失效项后优先单曲再整版。无损升级 Hi-Res 默认并存，有损升级可靠无损仅推荐清退。`copy_relations` 中记录的建议或已确认关系均不授予文件操作权限。旧副本在核实归档及备份后软删除，保留历史与失效引用。

**三方合并与文件级覆盖**

- 从 `tag_snapshots` 读取最后一致的字段值，与叠加 `file_overrides` 后的数据库拟写值、稳定后的文件实际值比较。`diff_json` 记录字段差异、判定及影响范围。涉及 LRC、图片或内嵌歌词只存摘要与状态。保留多值原序和未知标签。外部单曲 TITLE、署名修改默认进入快速审核。覆盖值不写入实体、目录模板或其他副本。
- `tags` 变更只有在音频内容一致、有当前文件哈希且具备基线或明确人工决定时才能接受。应用判断具体字段、锁定及冲突，重新核对文件哈希和修订号。暂缓时保留旧基线，部分解决时生成新的合并快照，未解决字段仍沿用旧值。`files.sha256` 仅在整文件变化已核实后更新。
- 移动只有身份唯一、原路径消失且目标安全时才自动重绑。相同 UUID 重复出现送审。缺失、损坏等由 `findings` 追踪。健康中心按异常、待审核和可改善分别查询变更、校验、补全及维护状态。

**执行与恢复**

- 文件维护按 draft → approved → executing → committed 执行，取消、失败或过期时保留步骤记录。除符合全部条件的 fill 外，进入维护方案的动作须用户以 `approve_maintenance` 指向当前方案，`change_json.snapshot` 绑定清单摘要的大写十六进制。自动采纳外部低风险字段只更新数据库与同步基线，不发起重写文件的维护方案。
- 执行前复查锁定、输入哈希、计划修订、磁盘状态及固定歌单引用。移除和替换提交时要求同批次独立的 original 备份、已校验且提醒时间距校验至少 30 天。应用在移出正式目录前核对每个源文件与 `backup_files`，包含独有附件和随行 LRC。标签改写遵守同样的原件保护要求。SQL 无法验证真实文件内容，失败时依 `operations.recovery_json` 恢复，禁止仅凭数据库状态删除原件。
- 旧库迁移需重建 `operations` 的双方案外键与 `track_lrc` 状态约束，原导入步骤保留 plan_id。已有来源无法核实时标记未知，无可信同步快照时先复核。恢复包保留维护历史与决定，外部备份负责音乐原件。恢复后先重扫，禁止重放文件操作。

### 2.11 高级检索、智能歌单和择优约束

对应[总体设计第 3.3～3.5 节](../design.md#33-高级检索与自然语言)。数据库负责标识、引用和状态约束，查询解析、质量判断和文件写入由应用执行。

**查询与条件版本**

- 模型返回的 `query_version` 和条件对象分别存为版本列及 `query_json`，不在 JSON 内重复维护版本。对象含 `where` 条件树、未知值策略、排序、种子、配额、时长等可选项。歌单的场景、去重、范围和方案以独立列为准。SQL 检查正版本号和 JSON 对象，Pydantic 逐版本验证节点、实体 UUID 及类型。未知版本停用并保留原文，禁止悄悄丢弃条件或交给模型重新解释。
- 别名只用于候选定位。名称读音与规范化派生文本在缓存重建。使用绑定参数和同一行的关联子查询，例如作品、用途和序号共用一个 `work_usages` 别名。多个关系分别用 `EXISTS` 避免行数相乘。同一份文件的条件共用 `copy_tracks` 定位。未知值采用显式分支，避免用 SQL 的 NULL 比较意外排除未知项。支持维护查询保留左连接产生的空缺。
- 历史可按会话清理。保存的条件和歌单各自持有完整快照，原始提问可省略或脱敏，不存歌词正文、密钥及模型内部推理。禁用模型后直接从条件重新编译。自定义策略仅允许注册的比较字段和方向。

**选取与身份**

1. `tracks.recording_id` 仅在确认录音后绑定。默认按已确认录音分组，缺失时使用持有曲目的独立键。歌曲模式优先按 `recordings.song_id`，缺失再退回录音或持有曲目。疑似相同的候选不构成分组依据。跨收录择优只允许同录音，`matched_track_id` 保留选中录音原本的命中来源。不同版本的过滤、母带分离和自定义分组由应用复核。
2. 用 `copy_preferences` 读取单曲和发行版首选，结合 `copy_relations.mastering`、`audio` 实测值、`track_provenance`、`track_lrc`、封面和曲目完整度进行逐级比较。录音首次发行日期取已核实的相关发行事件，作品首播取 `works.premiere`，不得用当前收藏的入库时间代替。依据不全时标示未知或仅为已知最早日期。
3. `quality_assessments` 仅在有判断依据时写入。`basis_json` 保存方法、版本、来源及必要证据引用。人工结论关联决定。视图 `current_quality` 要求文件、PCM 哈希及算法、采样边界和有效位深仍匹配。音频变化或 CUE 边界调整后旧结论不再参与选择。依据被撤回时应用同步清除现行判断并保留决定历史。无记录为未知，不因 FLAC 容器推断真实无损。疑似升频或有损来源只作风险提示，不自动认定伪造。
4. `playlist_items.owner_kind` 由条目类型生成，通过复合外键保证 `fixed` 只属固定歌单、`last_result` 只属智能歌单。入列时核对实际文件和采样定位所属曲目，禁止直接更新身份。录音或文件重映射后对比原引用，不能在导出时按新映射偷偷换源。冻结需新建固定歌单。
5. `playlist_overrides` 独立于上次结果。文件范围使用文件和曲目双键以区分 CUE 子曲目，指定文件只能用该范围。触发器拒绝已排除的播放项以及与指定文件冲突的同收录、同录音或同歌曲分组候选。应用校验决定归属、同组多重锁定、跨层级冲突及位置可行性。调整时在同一事务追加决定并替换对应规则，刷新不能清除规则。

**刷新、导出与迁移**

- 依赖从条件、方案和选择范围编译。除明确的对象外，对新入库、关联变化、排除、范围或全库择优登记主题级依赖，不能只索引上次命中。事件事务设置 `dirty` 并更新任务修订号。合并刷新请求，提交前核对输入与规则修订，过期结果丢弃重排。成功时在一个事务内仅替换该智能歌单的 `last_result`、重建依赖、递增 `result_revision`、记录刷新时间并清除脏标记。失败回滚，保留旧结果。
- M3U8 按歌单、结果修订和路径排队。管理路径先做库内规范化及目录边界检查。替换前复查路径、内容哈希与当前修订。失败保留旧文件，登记错误。显式导出和临时发送均禁用自动更新。库根重绑时重新定位固定项，路径不可用或 CUE 子曲目无法精确表示时报告并等待处理。
- 从核心库版本 4 迁移前先备份。旧 `fixed` 和 `last_result` 仅在副本、收录及历史文件唯一可核实时补文件 ID，旧 `include/exclude` 按原副本和曲目转换为文件范围调整并保留决定依据。旧条件按版本拆分出方案、场景、去重与范围。歧义、失联和无法升级的规则保留原始记录待审，不凭当前路径猜测。重建依赖后对比条数、顺序、人工项及选取差异。该流程为迁移设计，空库脚本不执行历史转换。

### 2.12 双屏工作台、审核草稿及分次提交

对应[总体设计第 2.8～2.12 节](../design.md#28-工作台与双屏布局)。同一套后端状态服务于整理批次、日常收件箱和曲库维护。呈现状态、未生效修改、正式决定和文件执行记录分别保存。

**窗口和待办**

- `ui_workspaces.window_key` 使用本机稳定的逻辑窗口键，不把显示器编号当作身份。`state_json` 按 `layout_version` 保存标签、筛选、排序、列布局、滚动锚点、勾选 UUID、跟随或固定状态。主横屏和副纵屏各自以 `WHERE window_key=? AND revision=?` 比较后写入并递增修订。无行更新时重读。布局损坏或显示器离线可回到单屏，不删除审核记录。
- 问题列表复用 `findings`、`plans.risk`、`match_assessments`、`external_changes`、`maintenance_plans` 和对应审核状态。风险按方案取最高级，问题按目标与问题码聚合，待补全独立统计。不同入口引用同一目标。`review_holds` 绑定可执行的导入或维护方案，转入替代方案须核对并迁移待办。到期或新证据只提示，明确恢复后才设置 `released_ms`。
- 来源 `inherit` 由服务解析默认值，已验收并显式启用的来源才能使用标准模式。按来源创建日常批次，历史批次初始保守。数据库在自动放行时再检查批次和相关来源，任何显式保守来源禁止导入自动批准或自动补曲。`plan_inputs` 在插入时检查同批次，转交待办采用新方案和新输入引用，不能改变历史归属。共享原包的清理仍需跨批核清全部引用。

**草稿与正式决定**

1. 编辑目标为当前方案或已有业务对象。`base_revision` 对应 `objects.revision`，`revision` 是该目标独立的草稿序号。两窗同时保存时，只有当前基础修订和紧接上次的草稿序号能写入。服务按目标和分组 UUID 识别重复请求。过期修改必须显示冲突、对比后重建，不能覆盖当前草稿。
2. `changes_json` 使用带类型的差异数组。每项记录字段、动作、旧值状态与新值或实体 UUID。未改字段省略，显式清空用独立动作。文本允许粘贴，结构化关系验证类型、范围、职责和顺序。逐项检查锁定、BAN、来源及输入快照。SQL 只验证数组及修订，具体动作由服务白名单验证。禁止保存歌词正文、时间轴或未经校验的 AI 命令。
3. 同一批量操作先列适用、跳过及冲突项，对用户批准的适用集合在一个短事务内追加差异。`undo` 与 `redo` 以新操作 UUID 追加反向或重放差异，保留原操作引用。全部撤销至无差异时追加 `discard`。`discard` 和 `applied` 以空数组结束当前草稿，旧历史不再参与待审判断。
4. `pending_review` 将有效暂缓与未结束草稿合并，阻止对应方案获批或继续执行。落实修改时，在同一事务内结束原草稿、使旧方案失效并登记重新计算任务。重新评估后生成新计划和快照，维护修改沿用 `maintenance_plans`。确认时为每份人工批准的方案写 `decisions`，未定版本沿用 `accept_unresolved`。勾选、草稿、AI 回复和暂缓解除均无批准效力。

**部分提交与恢复**

- 在同一短事务创建 `archive_runs`、插入已确认的 `archive_run_items`、封存并登记执行任务。任一项目变化则回滚本次建单，重新显示预览。调用方用提交 UUID 防重复，重试同一请求须核对原清单。清单只含用户确认的子集，自动放行也要创建清单，维护任务继续走独立审批。
- 插入时复核同批次、`approved`、`eligible_plans`、摘要和两类决定引用。位置从 0 连续排列且不超出预定数量，数量相符才可封存。执行及提交再次校验已封存成员和当前授权。已封存方案不得替换来源目标、策略摘要或批准。应用在执行前另核对实际源文件、输入关系、容量、锁定及完整方案哈希。
- 以 `plans.state`、`operations` 和 `jobs` 汇总各次结果，不重复维护一套完成计数。按 `approved → executing → committed` 推进，单份故障按操作流水恢复。改变输入或重新审批需新方案，保留历史清单。已提交后纠错走维护流程，不能退回草稿。批次内其他方案继续审核。
- 核心库版本 5 升级时先快照，新增来源策略默认继承，旧批次来源不明时人工核对。旧已完成记录保持历史，不能补造批准或自动重发。执行中的旧任务先按操作流水核对，未执行方案重新预览。迁移脚本尚待开发。恢复包保留可移植草稿、暂缓、决定和清单，窗口位置与勾选集仅供本机续审，跨机恢复不得自动执行。

### 2.13 前台会话、并发调度与异常恢复

对应[手动显存交接](../design.md#71-单卡异步调度与手动显存交接)及[前台应用生命周期](../design.md#77-前台应用生命周期与任务中心)。桌面和本机浏览器使用同一后端及调度器。每次启动由后端生成新的随机会话 UUID，不能由客户端指定或从快照恢复。应用关闭后没有常驻调度器、夜间窗口或操作系统定时唤醒任务。

**就绪与派发**

1. `jobs.state` 限于 `pending`、`waiting_dependency`、`waiting_resource`、`waiting_network`、`waiting_user`、`running`、`pausing`、`paused`、`retry_wait`、`recovering`、`completed`、`failed`、`cancelled`、`stale`。等待、暂停及重试需记录原因，只有退避状态设置 `retry_after_ms`。服务到期复查条件后才改回 pending。取消、暂停、失败和结果过期分开处理。
2. `resume_policy` 区分必要安全恢复 safety、轻量检查 light、默认人工继续 confirm、手动音频 manual_audio。启动时在开放派发前先隔离旧会话和未完成重型任务，恢复勾选或切换性能档不能自动续作。归档、转码及深检任务的恢复权限由后端按操作类型校验，不信任客户端传入的策略。已批准的归档清单与本次是否继续执行是两个条件。
3. 优先级从 P0 到 P5 按数字升序，默认 P3。`ready_ms` 是累计合格等待毫秒数，按本次运行的单调时钟计算增量并定期保存，停机或未就绪时不增加。6、24 小时各提升一级，P4、P5 最多提到 P3，72 小时同级优先。`settings` 存三档参数及本机资源上限，默认标准，手动选档。调度器在候选集上计算有效优先级，不修改原始级别。
4. `job_deps` 默认 block，前置成功才放行。continue 仅限明确的可选依赖，允许失败、取消、过期后继续。cancel 由应用取消下游。长环在插入时递归检查。已领取任务不允许临时改变依赖。`io` 的普通网络与本地文件分开计量，local 与 DSH 预约同一文本 GPU 名额。按 `source:<来源键>` 或 `ai:<配置 UUID>` 隔离并发和冷却。任务、批次预算仍以第 2.9 节的 ai_runs 和检索记录共同核算。

**领取、续租和关闭**

- 后端确认输入修订、授权、来源、实时资源和恢复策略，在同一短事务内插入 `job_attempts` 并分配全部 `resource_leases`。执行代次从 1 开始，必须等于 `jobs.attempts + 1`。触发器检查 pending、前置任务、渠道修订和 GPU 使用条件，成功后更新任务代次和 running。任一资源冲突时回滚整个领取事务，另记等待原因。同一物理 SSD 使用同一资源键，跨盘同时取得两端许可。并发上限由调度器根据性能配置控制。
- 每次续租必须匹配本次会话、Worker、任务和代次，由后端以可信当前时间验证未过期。`live_attempts` 提供仍匹配当前任务、授权和 GPU 代次的执行记录，`valid_until` 取执行与 GPU 租约较早的截止时间。检查点和成功提交受有效期限制。超时先查实际进程和文件，再把失联执行标为 interrupted，使任务进入 recovering。仅凭超时不能抢占正在写盘的进程。
- 结束执行时释放资源，分别转为完成、暂停、失败、取消、过期或待恢复。关闭的代次不可再改。重试、重启恢复和人工暂停后继续都会取得新代次，只有可重试故障增加 `retries`。通常最多再试三次，按约 30 秒、2 分钟、10 分钟退避。已达到预算、等待用户和可用性问题不进入盲目重试。
- `job_attempts` 表示一次 Worker 领取，`ai_runs` 表示一次带渠道、阶段和计费信息的模型调用。二者序号独立。Agent 等待用户时暂停执行并释放租约，业务任务转 waiting_user，保留会话引用。答复时重新领取并验证原运行。跨渠道切换必须先结束执行及在途模型运行。付费请求结果未知时先对账。
- `job_checkpoints` 按任务和步骤保存版本化进度、输入及参数引用和必要暂存哈希。已有检查点只接受当前有效代次、非倒退时间的更新。重用前核验文件、参数、模型、路由和策略，暂存丢失只重做受影响阶段。正式文件异常以 `operations` 和真实文件校验为准。歌词正文和时间轴禁止进入检查点、事件、错误及备份。

**手动音频批次**

- 用户选择范围并确认启动后，服务为每项音频任务写一条 `decisions`。目标为任务对象，`actor=user`、`action=start_audio`，`change_json` 包含 `session` 和 `input`，分别为本次会话 UUID 与输入哈希的大写十六进制值。批量点击可附相同的批次操作 UUID，便于覆盖不同整理批次。应用先验证清单、前置条件及显存，再开启音频阶段。新增任务不会继承已有许可。
- `gpu_owner` 由调度器以新代次登记，阶段为 preparing、ready、draining 或 recovering。文本预约仅表示本应用请求的互斥，不能据此装卸外部模型。音频任务领取要求 manual_audio、当前会话、有效 start_seq、未撤销、输入相同及 ready 状态的音频预约。GPU 执行部分唯一索引保证同时最多一个。结束批次或暂停时先停止派发，保存检查点，释放自有模型，撤销未使用的许可并清理预约。重启即使输入未变也需要新会话的启动决定。
- 普通 AI 调用、模型状态探测及 DSH 路由均须先确认不会隐式装载 Strata。独立外部进程的实际占用、用户是否点击、是否达到资源阈值和运行中是否需要让出 GPU 由后端核实。数据库不能用来判断其他软件的状态。

**版本 6 升级到 7**。迁移前生成可验证快照。在隔离库显式映射旧状态，例如 queued → pending、done → completed。按原含义重算优先级，旧 attempts 和 checkpoint 仅作历史依据，未验证的阶段回到人工核查。不得伪造历史心跳、模型占用或启动许可。迁移或恢复不重建实时租约，不重发付费请求，不沿用上次会话授权。新脚本仅用于空库。

## 3. 缓存库与常用检索

| 表 | 关键字段 | 用途 |
| --- | --- | --- |
| responses | cache_key, provider, fetched_ms, expires_ms, codec, payload | 按请求摘要缓存检索响应，按时间和空间预算淘汰。 |
| fingerprints | pcm_hash, engine, fingerprint | 按音频内容及算法版本重用指纹。已确认的判断、比较依据及人工纠错留在核心库。 |
| search_docs | id, uuid, revision, normalized | 原文派生的检索副本，按 UUID 与修订号对账。 |
| search_fts | normalized | FTS5 trigram 外部内容索引。维护时同步变更索引，批量重建执行 cache.sql 中的 rebuild 指令。 |

缓存删除后可重扫。原始响应默认只放缓存，用户手动选择的原始资料另存于音乐库。核心库保存来源、哈希、结构化比对结论和必要反证。建议缓存设置可调整的容量上限，优先淘汰过期响应。日文标题使用规范化后子串检索，短词另走名称索引或小范围扫描。关系条件依赖核心库的正反向索引，FTS 只负责找名称候选。

### 3.1 指定作品的全部持有曲目

```sql
SELECT c.id AS copy_id, t.id AS track_id, t.recording_id, t.title,
       r.title AS album, r.edition, t.disc_no, t.track_no,
       c.library_id, c.rel_dir, f.rel_path, f.state, ct.subsong,
       ct.start_sample, ct.end_sample, a.sample_count
FROM tracks t
JOIN releases r ON r.id=t.release_id
JOIN copy_tracks ct ON ct.track_id=t.id
JOIN copies c ON c.id=ct.copy_id
JOIN files f ON f.id=ct.file_id
JOIN audio a ON a.file_id=f.id
WHERE t.recording_id IN (
    SELECT recording_id FROM work_usages
    WHERE work_id=:work_id AND status='confirmed'
)
AND NOT EXISTS (
    SELECT 1 FROM objects o WHERE o.id IN (c.id,t.id,f.id,r.id,t.recording_id)
    AND o.retired_ms IS NOT NULL
)
ORDER BY r.release_date,r.id,c.id,t.disc_no,t.track_no;
```

同一录音在这部作品中有多个用途也只返回每份持有曲目一次。用途明细另取。只看 OP 时把 `usage='OP'` 放进同一子查询。生成普通歌单时默认按已确认的 recording_id 择一，并报告失效文件、离线库及无法精确引用的整轨子曲目。

### 3.2 区分从未收齐与归档后丢失

```sql
SELECT t.disc_no,t.track_no,t.title,
       CASE WHEN ct.track_id IS NULL THEN 'uncollected' ELSE f.state END AS issue
FROM copies c
JOIN tracks t ON t.release_id=c.release_id
LEFT JOIN copy_tracks ct ON ct.copy_id=c.id AND ct.track_id=t.id
LEFT JOIN files f ON f.id=ct.file_id
WHERE c.id=:copy_id AND (ct.track_id IS NULL OR f.state<>'present')
ORDER BY t.disc_no,t.track_no;
```

本查询以已知曲目表为准。官方清单尚不齐全时另比较 expected_discs 和 expected_tracks，标为待核实。不能从扫描结果反推专辑一定完整。

## 4. SQLite 文件尺寸

使用 [measure.py](measure.py) 在开发机 SQLite 3.53.4 创建临时库，提交并截断 WAL 后按页数乘页大小测量。两组各跑一次，UUID 和哈希采用随机字节模拟，复跑会有小幅浮动。表内各行是该阶段的**累计文件大小**。

| 阶段 | 300 张 / 5,000 条 | 3,000 张 / 50,000 条 |
| --- | ---: | ---: |
| 核心库，发行、录音、文件、标签、署名和部分审核 | 10.14 MiB | 95.57 MiB |
| 核心库，加外置 LRC 文件记录、映射及审核状态 | 11.16 MiB | 106.13 MiB |
| 核心库，加输入、匹配、候选证据及发行事件 | 12.85 MiB | 123.33 MiB |
| 核心库，加运行与检索历史 | 13.00 MiB | 124.75 MiB |
| 核心库，加逐曲来源与外部修改记录 | 13.44 MiB | 129.24 MiB |
| 核心库，加别名、智能歌单、依赖及最近结果 | 13.65 MiB | 131.51 MiB |
| 核心库，加逐曲音质判断 | 13.71 MiB | 132.16 MiB |
| 核心库，加草稿、暂缓、批准及分次提交 | 13.84 MiB | 133.45 MiB |
| 核心库，加执行历史、检查点与调度事件 | 13.90 MiB | 134.04 MiB |
| 缓存库，检索文本 | 0.95 MiB | 9.15 MiB |
| 缓存库，加全文索引 | 1.27 MiB | 12.37 MiB |
| 缓存库，再加指纹 | 8.03 MiB | 80.01 MiB |
| 缓存库，再加响应 | 10.56 MiB | 105.26 MiB |

**测量假设**

- 每张约 16.7 条收录，每版一份分轨收藏，每条对应独立歌曲、录音、音频文件，3 项署名、1 份约 340 字节标签快照、2 项字段状态，20% 有作品用途，10% 有一条审核记录。
- 60% 的收录具有独立 LRC。仅模拟文件清单、哈希、映射、来源类型和审核状态。5 万条收录中的 3 万份 LRC 约增加 10.56 MiB。歌词行数和时间轴精度不增加核心库的行数。
- 每张专辑一条方案、一份匹配评估、一个发行事件和三份轻量候选及证据。每首增加原始输入、方案引用及逐曲匹配记录。5 万条收录共增加约 17.20 MiB。每张专辑另模拟一个本地任务、一次模型运行和一次检索，合计增加约 1.42 MiB。没有模拟实际网页响应全文、图像或 OCR 原图入库。
- 每首模拟一条初始来源，另为 5% 的音频登记一条待审核 TITLE 外部修改。较大样本增加 4.49 MiB，不包含多年改签及逐次备份的累积。
- 每版一条别名，共用一份均衡方案。每 100 条收录模拟一张智能歌单，每张有一条主题依赖及 100 条最近结果。大样本中 500 张歌单连同别名等增加约 2.27 MiB。另给 10% 的收录登记音质判断，增加约 0.65 MiB。未模拟大量多轮历史、手工调整和导出记录。
- 每张专辑模拟一次草稿编辑，10% 暂缓，其余放弃草稿并人工批准原方案，每次最多提交 100 张。大样本 300 张暂缓、2,700 张分 27 次封存，含一个窗口状态共增加约 1.29 MiB。未模拟长期逐字段编辑与反复撤销。
- 每张专辑一条 Worker 执行记录和一份轻量检查点，10% 的任务另有一条调度事件。大样本执行历史等增加约 0.59 MiB。未模拟多年多轮重试、大量逐曲暂存引用或完整运行日志。
- 每条收录一份规范化文本及 1 KiB 模拟指纹，每张专辑一份 8 KiB 模拟响应。模拟文本重复度较高，真实来源数量及全文索引增长需另测。
- 上表已含索引。通过在内存副本中移除显式创建的索引估算其占用，核心库约 1.79 / 16.49 MiB 属于此类索引。该分项不含自动索引。
- 未模拟大量候选、历史任务、原件备份清单、海量附件、长期改签或碎片。实际音频、封面、LRC、临时音频、模型、WAL 峰值及备份另算。每额外保留 5 万份 4 KiB 的审核证据，仅载荷就增加约 195 MiB。

| 规模 | 核心库含调度历史 | 同比例缓存 | 14 份未压缩周期快照 |
| --- | ---: | ---: | ---: |
| 1,000 张、约 1.67 万条 | 45 MiB | 35 MiB | 0.61 GiB |
| 3,000 张、5 万条 | 134 MiB | 105 MiB | 1.83 GiB |
| 10,000 张、约 16.7 万条 | 447 MiB | 351 MiB | 6.11 GiB |
| 30,000 张、50 万条 | 1.31 GiB | 1.03 GiB | 18.33 GiB |

除 3,000 张外，上表按相同密度线性推算。按周 8 份、按月 6 份，假设 14 份均独立且等大，缓存不备份。同一快照兼属两个周期时实际占用可下降。取消小时和每日定时备份，继续即时导出人工决定。迁移前、批量操作前、手动快照、恢复包及日志单独计算。原件暂存按实际处理文件的体积估算。

**后续研究**。以独立完整快照为基准，比较单份压缩和跨快照去重的空间收益、校验成本及恢复故障影响范围。首版容量预算不预扣节省量。

## 5. 复核与落地

```powershell
py -3 docs/database/check.py
py -3 docs/database/measure.py 5000
py -3 docs/database/measure.py 50000
```

[约束示例](check.py) 用内存库测试 170 个无效写入，另验证正常提交、同规格及相同哈希并存、相邻 CUE 区间、解除后重新 BAN、首次人工接受、验证后商业及同人策略分别放行、撤销后拦截和规则审批、证据来源与手动存档、三种处理方式切换、交互等待、过期回调拒绝、首选项与覆盖、外部标签基线、缺位补入、同规格重叠及移除前备份。新增检索历史、条件格式、音质依据失效、固定项保留、智能换源、CUE 局部排除、锁定及导出状态测试。另验证两窗旧修订、暂缓、来源限制、冻结清单、授权撤回及同批分次提交。调度测试覆盖依赖环、资源互斥、失联恢复、检查点换代、过期回调、会话和音频启动决定。均为数据库测试，不调用外部服务。容量测试只创建临时数据库，显式索引测量使用额外内存副本。主力机仍需验证 FTS5、真实日文短词命中、批量写入、并发备份和恢复。

建议首批开发先跑通发行、收录、持有映射、文件校验、审核及恢复流水，再接关系检索与 M3U8，最后接入检索、歌词及 GPU 队列。正式迁移前补齐跨表状态迁移测试、并发锁定、旧任务失效、审核授权、断电恢复及侧车文件往返测试。
