# GitHub automation

Small account maintenance workflows for Carmine Paolino's repositories.

## Copilot review fallback

GitHub's automatic PR reviews use the PR author's Copilot access and credits.
This workflow checks every 15 minutes for open PRs in private repositories that
still lack a Copilot review, then requests at most one review as the repository
owner. Public repositories get CodeRabbit's free reviews instead.

It waits until the PR has been quiet for 15 minutes and skips drafts, archived
repositories, forks, reviews of the current head commit, and pending Copilot
work. A new head commit makes an older review stale and eligible for another
review. It requests at most once per head when acting as the owner. GitHub's
review commit and request timeline data provide that history, so no separate
database is needed.

It requests reviews only while more than 5% of the included quota remains and
paid overages are disabled. Unknown quota data stops the fallback. This uses
GitHub's internal quota endpoint, which may change; if it does, the workflow
stops requesting reviews until updated. It does not change billing settings.
Other Copilot activity can spend credits between the quota check and a review.

Only the default branch's script runs. The workflow never checks out or executes
PR code. Logs contain counts and outcomes without private repository names,
PR text, tokens, or quota responses.

### Setup

The `COPILOT_GITHUB_TOKEN` Actions secret must contain the owner's fine-grained
personal access token with:

- Account permission: **Copilot Requests**, preserving quota access.
- Repository permission: **Pull requests: Read and write** for the repositories
  to review. GitHub also requires Metadata read access.

Use **Actions > Copilot review fallback > Run workflow** with `dry_run` enabled
to check eligibility without spending review credits. Expected API, credential,
or quota problems cause a quiet skip instead of repeated failure emails.
Set the `COPILOT_REVIEWS_ENABLED` Actions variable to `true` after the token's
review permissions have been verified to enable scheduled requests.

Run the offline checks with
`ruby -Itest -e 'Dir["test/**/*_test.rb"].sort.each { |file| require_relative file }'`.

The schedule is a request to GitHub, not a guaranteed 15-minute timer. GitHub
may delay scheduled workflows by hours. To catch up after a delay, each run
handles every eligible pull request, oldest first, until the included-credit
reserve is reached. A Copilot request that remains stalled for two hours may be
retried, up to three attempts for one head commit.

References: [GitHub's review billing rules](https://docs.github.com/en/copilot/concepts/agents/code-review)
and [requesting reviews through the API](https://docs.github.com/en/copilot/how-tos/use-copilot-agents/request-a-code-review/use-code-review).

## Screenshot requests

Every managed repository asks for before-and-after screenshots of user-visible
interface changes. This hourly workflow enforces that on open, non-draft pull
requests in the same repositories as the repository policy: active repositories
that are not forks, plus `OWNED_FORKS`.

It reads the latest Copilot review of the pull request's current head. A
`User-visible UI impact:` line decides when Copilot writes one: `none` means no
visible change, anything else means a visible change. Copilot's current review
overview usually omits that line, so a finding that asks for screenshots,
before-and-after or light and dark captures, a screen recording, or visual
evidence, or a sentence saying the change has user-visible UI impact, counts
too. Findings under "Resolved since last review" do not. Without a Copilot
review of the current head, nothing changes.

When the review reports a visible change and the description has no image or
video (a Markdown image, `<img>` or `<video>`, a GitHub attachment, or a link to
a PNG, JPEG, GIF, WebP, AVIF, MP4, MOV, or WebM file), the workflow adds a
`needs-screenshots` label, creating it if needed, and posts one short comment
asking for screenshots or a short recording of demo content in light and dark
themes, never real user data, attached to the description rather than
committed to the repository. A hidden marker in that comment keeps it from
ever being posted again on the same pull request, and the label is only added
with it, so a maintainer who removes the label keeps it removed. Once the
description shows media, the label is removed; the comment stays. Commented-out
template text and code blocks do not count as media.

The owner's pull requests follow the same rule. Pull requests from bots such
as Dependabot, GitHub Actions, and the Copilot coding agent are skipped, as are
pull requests updated in the last 15 minutes, which gives authors time to finish
the description. Detection depends on Copilot noticing the visible change, so a
change Copilot does not flag is not caught.

Only the default branch's script runs. The workflow never checks out or executes
PR code. Logs contain counts without repository names or PR text, and a pull
request that hits an API error is counted and skipped.

It uses `REPOSITORY_POLICY_TOKEN`, whose **Pull requests: Read and write**
permission covers reading reviews and, for pull requests, creating labels,
labelling, and commenting on every managed repository. Use **Actions >
Screenshot requests > Run workflow** with `dry_run` enabled to see how many pull
requests would be labelled or commented on, then set the
`SCREENSHOT_REQUESTS_ENABLED` Actions variable to `true` to enable scheduled
runs.

## Repository policy

The daily repository-policy workflow reconciles every active repository owned
by the account, including private repositories and forks. It excludes only
archived repositories. Empty repositories receive applicable settings but no
policy-file pull request or default-branch ruleset until they have an initial
commit. For repositories that are not forks, it:

- watches all repository activity for the owner;
- enables issues, discussions, and pull requests, and disables wikis and
  projects;
- allows squash merges only and deletes merged branches;
- adds a ruleset requiring linear history on the default branch while still
  allowing direct maintainer commits;
- enables vulnerability alerts but disables Dependabot security-update pull
  requests;
- turns on, for public repositories, private vulnerability reporting, secret
  scanning with push protection, and CodeQL's default setup;
- opens one pull request when `AGENTS.md`, Copilot instructions, triage policy,
  or the funding configuration (GitHub Sponsors and Patreon) is missing;
- adds the owner's Patreon page to an existing `.github/FUNDING.yml` that names
  none, keeping its other entries and comments, in that same pull request;
- appends the release-notes guidance and the pull request rules to an existing
  `AGENTS.md` that lacks them, or updates unedited earlier copies, in that
  same pull request;
- upgrades unedited earlier CodeRabbit configurations, removes unedited Copilot
  Triage workflows, and brings each triage policy to the account's settings, in
  that same pull request;
- adds a zizmor workflow that audits the repository's GitHub Actions workflows,
  in that same pull request, when it has workflows and none of them runs zizmor;
  and
- removes `.github/dependabot.yml` in that same pull request so version-update
  pull requests stay disabled.

The baseline agent policy uses trunk-based maintainer development and requires
visual evidence for user-interface changes, attached to the pull request
rather than committed. Existing policy files, apart from the managed
`AGENTS.md` sections and unedited earlier templates, are never overwritten because
project-specific instructions, such as Spotifast's, are more useful than a
generic replacement. All files for a repository are added in
one commit so the policy proposal triggers only one CI run per workflow.

### Maintainer triage

Issues, pull requests, and discussions are triaged by the Maintainer triage bot
on the Chat with Work GitHub App, as `chat-with-work[bot]`: it answers, labels,
closes what the policy lets it, requests reviews, and keeps its board on the
bot's page, mirrored to the account's
[Maintainer board](https://github.com/users/crmne/projects/1). Its daily sweep
keeps that board true without a model. It lives in Chat with Work, not here, and
uses no workflow, Actions minutes, or secret in these repositories. What this
repository keeps is the policy it reads.

It replaced Copilot Triage's two workflows, `issue-assessment.yml` and
`board.yml`. A copy matching one of `RETIRED_WORKFLOW_DIGESTS` was never edited
in its repository and is removed in the policy pull request; one edited by hand
is reported and left alone, and still runs until someone removes it. While a
repository's `issue-assessment.yml` is active, that repository stays excluded on
the bot, so the two never answer the same item.

Account-wide triage settings live in [triage/account.yml](triage/account.yml):
closing duplicates and finished issues, out-of-scope pull requests, Copilot
reviews for private repositories only, and the maintainer. Each repository's
`.github/triage.yml` starts with `extends:` that file and keeps only what is its
own: labels, sources, replies, documentation links, and instructions. When a
policy still repeats account settings unchanged, they are dropped, so a change
to the account file reaches every repository without a pull request; a setting
a repository changed stays and wins. `AGENTS.md` also joins each policy's
`sources`, and an unedited instruction to leave closure to the maintainer is
dropped. Instructions are the exception to sharing: a repository's own
`instructions` replace the account's, so the account file holds none. The
triage template's instructions name the pull request rules for new
repositories; existing ones find them in `AGENTS.md`.

Repositories also get a `.coderabbit.yaml` when they have none: CodeRabbit's
chill profile, with `request_changes_workflow` so a clean pull request gets an
approval and one with findings gets "changes requested". Both are review
events the bot hears, so its board knows when CodeRabbit found nothing. Two
pre-merge checks in error mode enforce the pull request rules: one fails a pull
request that commits review evidence, the other one that takes a dependency
from anywhere but its registry and the maintainer's repositories. A
configuration matching an earlier template in `PREVIOUS_TEMPLATE_DIGESTS` is
upgraded; an edited one is reported and kept.

A repository with GitHub Actions workflows gets `.github/workflows/zizmor.yml`
(`templates/zizmor.yml`), which runs [zizmor](https://docs.zizmor.sh) when
anything under `.github` changes, on pull requests and on the default branch.
zizmor reports workflows that could leak or misuse credentials: actions not
pinned to a commit, tokens with more access than a job needs, checkouts that
keep their token, and code injected through expressions. A public repository
sends its findings to code scanning, under the Security tab, and the check
never fails. Code scanning costs extra on a private repository, so there the
findings are printed in the job log and a high-severity one fails the check.
In a private repository it runs on pull requests only, not on pushes, because
Actions minutes cost money there.
The workflow holds no secret, pins its two actions to commits, and is added
once: Renovate moves the pins afterwards, so copies are never upgraded from
here. A repository with no workflows, or with a workflow whose file name
contains `zizmor`, is left alone. This repository runs the same file.

The security features are the ones GitHub gives public repositories for free;
private repositories would need a paid license, so they get none. CodeQL's
default setup is turned on where GitHub finds a language it can scan, and again
later for a repository that gains one. It would disable a CodeQL workflow the
repository already has, so a repository with a workflow whose file name contains
`codeql` keeps its own. Default setup does not scan pull requests from forks:
their findings show up once merged. A feature GitHub refuses is reported and
skipped without holding back the others. Dependabot malware alerts have no
documented API and are turned on by hand.

Every repository's `renovate.json` extends `renovate/default.json` here, the
account's Renovate policy: one pull request per repository each Monday morning
(Berlin) with every minor and patch update, merged once CI passes and each
release is three days old; security fixes at any time, also merged on green;
majors one at a time, left for review; no Dependency Dashboard. GitHub Actions
are pinned to commits, with the version kept in a comment, in that weekly pull
request: a tag can be moved to other code, a commit cannot, and it is the
finding zizmor reports most. Commit-pinned
git dependencies (our patched forks), egui and winit are never moved, and the
fastframe crates move together. Go updates run `go mod tidy`, so `go.sum` drops
old hashes and CI's tidy checks pass. Ruby is its own group, opened at any time
a day after a release, so `.ruby-version`, the Dockerfile, the Gemfile and mise
move in one pull request. Ruby 4.1 is held back until the gems our apps need
run on it. Two custom managers cover what Renovate's own can't
write: a base image's version in an `ARG` with a suffix on the `FROM` line
(`ARG RUBY_VERSION=4.0.9`, `FROM ruby:$RUBY_VERSION-slim`), and a `.ruby-version`
in the `ruby-4.0.9` form. Renovate's own onboarding `renovate.json` is
upgraded to point here; a repository's own configuration is reported and kept,
and should add the preset to its `extends`.

The release-notes guidance (`templates/release-notes-guidance.md`) follows
Spotifast's style: read the previous two stable releases (or the most recent
prereleases when there are fewer), a short summary, media, `New` and `Fixed`
items that credit implementers and reporters, a `Thanks` section, a
full-changelog link, hand-written notes committed before tagging instead of
generated ones, and no release for every fix. It states the outcome rather than
one mechanism: `body_path`, `gh release create --notes-file`, GoReleaser's
`--release-notes`, and `gh release edit --notes-file` all qualify, and a
repository whose release path still generates notes switches it when preparing
its next release. Every repository is eligible, even one that has not
published a release yet: apart from the em-dash rule, the guidance says it
applies only when the repository publishes GitHub releases, so checking release
history would add API calls without changing the advice.

The guidance is one account-wide section, not a per-repository document. It
sits between `<!-- github-automation: release-notes -->` and
`<!-- /github-automation: release-notes -->` markers, in new `AGENTS.md` files
and when appended to an existing `AGENTS.md`. It is appended only when the file
has no marker, no heading starting with `Releas` (such as `## Releases` or
`## Releasing`), and no mention of release notes. A marked section that holds
the current guidance is left alone. One that holds an unedited earlier version
is replaced in place; blocks appended before the end marker existed run to the
end of the file and are recognized the same way. Earlier versions are known by
the SHA-256 digests in `PREVIOUS_RELEASE_NOTES_DIGESTS`, so add the outgoing
digest whenever the template changes. A section edited in its repository is
reported as edited locally and never overwritten: fix the template here instead,
and replace the local edit by hand. The section and the Copilot instructions
both ask reviewers to report a mismatch rather than edit inside the markers.
Nothing else in the file changes, and symlinked or unreadable files are left
alone. Files are read at the default-branch commit the proposal builds on, so
an update cannot revert a concurrent change.

The pull request rules (`templates/pull-request-guidance.md`) are a second
account-wide section, between `<!-- github-automation: pull-requests -->` and
`<!-- /github-automation: pull-requests -->` markers, kept current the same
way with `PREVIOUS_PULL_REQUESTS_DIGESTS`. Review evidence (screenshots,
captures, comparison pages, recordings) goes in the pull request, never the
repository. Dependencies come from their package registry or from
repositories the maintainer controls; a git dependency or a patch, override,
or replace entry may point only there, and adding or changing one needs the
maintainer's explicit approval. Contributors' pull requests had committed
review folders and pointed dependencies at their own forks. Unlike the
release-notes guidance, the section is appended even to an `AGENTS.md` with
rules of its own, since a repository's own words rarely cover both.

Forks follow their upstream's workflow, so the policy leaves most of them
alone. They are watched, get vulnerability alerts, and have Dependabot security
pull requests disabled: these only affect the owner's notifications and never
change the fork's code or history. They receive no other repository or security
settings: enabling issues and discussions would draw reports away from upstream,
and squash-only merges, branch deletion, and merge-option changes would diverge
from how upstream accepts work. They receive no linear-history ruleset, which
would reject syncing an upstream that uses merge commits, and no policy-file
pull request (agent guide, Copilot instructions, triage, funding, release-notes
guidance, or `dependabot.yml` removal), since those files would then have to be
kept out of every pull request sent upstream.

A fork that is the owner's own project rather than a way to contribute upstream
is listed in `OWNED_FORKS` in `bin/reconcile_repositories.rb` and gets the full
policy, like any owned repository. `ArduinoTec-Pedals` is the only one.

Repositories in organizations the owner maintains are listed in
`ORGANIZATION_REPOSITORIES` in `bin/reconcile_repositories.rb` and get the full
policy too, including screenshot requests, apart from `FUNDING.yml`, which
would point the organization's project at the owner's own Sponsors profile.
`berlinrb/berlinrb.org` is the only one. A fine-grained token reaches a single
account, so each organization needs its own: a fine-grained token created by
the owner with the organization as resource owner, the same repository
permissions as `REPOSITORY_POLICY_TOKEN`, stored as `<ORGANIZATION>_POLICY_TOKEN`
(such as `BERLINRB_POLICY_TOKEN`) and passed by both workflows. Without it, the
organization's repositories are skipped. Such a token cannot manage the
owner's watching, so watch those repositories by hand. CodeRabbit must be installed on the
organization separately.

Each run opens at most 25 policy pull requests (`PULL_REQUEST_LIMIT`), so a
change that reaches every repository goes out over several runs instead of
starting CI everywhere at once; the rest are reported and picked up next time.

Set the `REPOSITORY_POLICY_TOKEN` Actions secret to a fine-grained owner token
with Administration, Contents, Pull requests, Workflows, and Metadata access for
every managed repository. Workflows access is what allows the policy pull
request to remove retired workflows. Run the workflow manually in dry-run mode first, then set the
`REPOSITORY_POLICY_ENABLED` variable to `true`.

Two settings cannot currently be fully enforced through the documented REST
API. Public repositories participate in the GitHub Archive Program by default,
but the “Preserve this repository” opt-out checkbox has no documented API.
Likewise, releases point to tags rather than branches, so GitHub has no native
“release only from the default branch” repository switch. Release workflows
must be adapted individually to verify that their tag commit is reachable from
the repository's default branch before publishing; a separate generic check
cannot gate an existing publisher. Social previews require an intentional image
asset; they should be audited separately rather than filled with a generic image.
