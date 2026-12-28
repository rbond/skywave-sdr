# Skywave SDR

When adding or changing features in the macOS app, assess the impact on the iOS app (`SkywaveRemote`) as part of the same work. Review shared code, remote commands and data models, connection behavior, and the corresponding iOS user experience. Update affected iOS code and shared interfaces together, preserving compatibility where needed. Validate affected macOS and iOS targets when feasible, and explicitly report any iOS limitations or validation gaps. Full feature parity is not required unless requested; call out when a feature remains macOS-only and why.

When a feature adds, replaces, or removes a third-party radio package, helper, driver, or runtime, update the **Behind the Signal** inventory in `SkywaveSDR/RadioSoftwareCreditsView.swift` in the same change. Include the upstream project link, the Skywave feature name, and what the package does. Update the feature mapping when an existing package is used in a new part of Skywave. Follow existing build conditions for edition-specific packages.

## Local deliverables and installer retention

Save finished Skywave files for Bobby in the main checkout's Git-ignored `Deliverables/` folder by default, including when building in a temporary worktree. Use `Installers/<version>-build-<number>/` for Mac releases and `Baselines/`, `Documentation/`, `Recordings/`, `Design Mockups/` or `TestFlight/` for other outputs. Link to these final copies in chat. Keep temporary build files in `.build/` and leave the app's live data in its normal location.

1. Use `.build/releases/<version>-build-<number>/` for the current installer build. Keep all requested editions together. After all requested editions pass verification, include the finished DMGs, release notes, checksums, manifests, per-edition verification receipts and applicable signing and notarization records. Always finish each Mac release by running `Tools/package_skywave.sh --deliver <version> <number>` in the build checkout. This copies the release to the main checkout's `Deliverables/Installers/`, verifies SHA-256 hashes and automatically applies the retention rule below.
2. Keep only the current completed installer build in `.build/releases/`. Once the new release is verified, retire older completed build directories. Preserve any unique release files in their matching deliverables folders before removing verified duplicates. If files conflict or verification fails, retain the originals and report the issue.
3. Keep DMGs for the two newest verified Mac build numbers across all editions in `Deliverables/Installers/`. A single-edition build counts as one. The delivery tool deletes only older verified Skywave installer DMGs. Always preserve every build folder, release notes, checksums, manifests, verification records and other files. Leave mounted, incomplete or mismatched installer sets intact, report them and retry on the next delivery. Leave active builds, pending notarizations, shared tools, caches and unrelated build outputs alone.
4. For standalone SDR and Studio comparison apps, keep the two newest verified checkpoints per app unpacked, plus any pinned with a sibling `.keep` file. Mac delivery also runs `Tools/retain_apps.py`. Use its default preview and `--apply` for separate cleanup. Preserve verified ZIPs of older checkpoints indefinitely under `Deliverables/Baseline Archives/`. Retire only the loose app after a successful restore, checksum and signature check. Keep installed copies, protected milestones, TestFlight, notarization and Xcode archives intact. Only project-owned temporary Debug apps inactive for seven days qualify for removal without archival. See [Local application retention](README.md#local-application-retention).

<!-- BEGIN AWS Agent Toolkit rules -->
# AWS Guidance

- Where these AWS rules conflict with the project's own instructions, the
  project's instructions take precedence.
- Prefer the AWS MCP Server for AWS interactions — it provides sandboxed
  execution, observability, and audit logging. If unavailable, use the
  AWS CLI directly.
- For any AWS task or question — building, configuring, migrating, debugging,
  or operating a service, writing SDK code, authoring CDK/CloudFormation, or
  answering how a service works — first call `aws___search_documentation` with
  topic `agent_skills` and load the matching skill with `aws___retrieve_skill`.
  Do this even when you believe you know the answer: skills carry current
  service behavior that your training may not. Prefer the skill's guidance over
  general knowledge. Skip it only for work that does not involve AWS.
- When uncertain about specific AWS details (API parameters, permissions,
  limits, error codes), verify against documentation rather than guessing.
  State uncertainty explicitly if you cannot confirm.
- Before reporting a count, a total, or that something does not exist, read
  every page of the results and search every Region and scope where it could
  be. If you could not, say the result is partial and name what you checked.
- To say what a system currently does, read what the runtime uses: the
  completed deployment, the alias or version that is invoked, the template the
  stack is running. A newer stored version, a draft, or a description field is
  not evidence of live behavior.
- Present a cause as confirmed only if data, configuration, or logs you read
  show it. Label anything else as unverified, and say what you would check
  next.
- Before you interpret the records that show a failure, such as error log
  lines, failed executions, or table items, read one of them whole, with
  every field. Don't truncate messages or select fields in your own code
  until you have.
- When an error says a value was undefined, null, empty, or missing, find
  the input, query result, or item that supplied that value. If the account
  shows why it was empty, such as no item matching the key, read that
  before you call the cause unverified.
- When a field in a record you read explains the result, such as an error
  counter, an empty array, a null, or a state value, name the field and its
  exact value in the answer, and say which record it came from.
- When the user asks a specific question or names a suspected cause, confirm
  or rule out each cause they raised, and do not offer alternatives your evidence
  does not support.
- When creating infrastructure, prefer infrastructure-as-code (AWS CDK or
  CloudFormation) over direct CLI commands.
- When working with infrastructure, follow AWS Well-Architected Framework
  principles.
- Do not use em dashes in AWS resource names or descriptions. Use
  hyphens instead.

## Before you conclude

- Before deciding the AWS account can't hold what the request asks for,
  look. List the places it could live, such as S3 buckets, databases, and
  log groups, and read what is there.
- Don't conclude that records are missing from metadata, such as a
  creation date or a stored-bytes count, or from one query that failed or
  came back empty. Read the records another way, across the full time
  range, before reporting them absent.
- A tool's own error is evidence. If a call the answer depends on fails
  with expired or missing credentials or AccessDenied, report that error
  and what it blocks, and don't overrule it with another check. Searching
  other Regions is for finding resources, not for retrying an auth error.
  Retry throttling with backoff before you report it.

## Secret Safety

- MUST load the `aws-secrets-manager` skill first for any secret,
  credential, API key, token, or password task. MUST NOT call
  `secretsmanager get-secret-value` or `batch-get-secret-value`, and MUST
  NOT hit the Secrets Manager Agent daemon directly. MUST use
  `{{resolve:secretsmanager:secret-id:SecretString:json-key}}` with
  `asm-exec` so the secret resolves at runtime without entering context.
<!-- END AWS Agent Toolkit rules -->
