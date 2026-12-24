require 'minitest/autorun'
require_relative '../bin/reconcile_repositories'

class ReconcileRepositoriesTest < Minitest::Test
  def test_repository_settings_enable_pull_requests
    assert_equal true, ReconcileRepositories::REPOSITORY_SETTINGS.fetch(:has_pull_requests)
  end

  def test_policy_branch_uses_git_objects_instead_of_one_commit_per_file
    source = File.read(File.expand_path('../bin/reconcile_repositories.rb', __dir__))

    assert_includes source, 'git/blobs'
    assert_includes source, 'git/trees'
    assert_includes source, 'git/commits'
    refute_includes source, '@api.put("repos/#{name}/contents/'
  end

  class ScopeAPI
    def get(path)
      return { 'login' => 'crmne' } if path == 'user'

      name = path.delete_prefix('repos/crmne/')
      {
        'full_name' => "crmne/#{name}",
        'archived' => name == 'archived',
        'fork' => name == 'fork',
        'private' => name == 'private'
      }
    end

    def all(_path)
      %w[public private fork archived].map do |name|
        { 'full_name' => "crmne/#{name}", 'archived' => name == 'archived', 'fork' => name == 'fork' }
      end
    end
  end

  class RecordingReconciler < ReconcileRepositories
    attr_reader :names

    def initialize(*args, **kwargs)
      super
      @names = []
    end

    private

    def reconcile(repo)
      @names << repo.fetch('full_name')
      0
    end
  end

  def test_includes_private_repositories_and_forks_but_excludes_archived_repositories
    reconciler = RecordingReconciler.new(ScopeAPI.new, owner: 'crmne', templates: '.', dry_run: true)

    capture_io { reconciler.run }

    assert_equal %w[crmne/public crmne/private crmne/fork], reconciler.names
  end

  class OrganizationAPI
    attr_reader :reads

    def initialize(login: 'crmne')
      @login = login
      @reads = []
    end

    def get(path)
      @reads << path
      return { 'login' => @login } if path == 'user'

      { 'full_name' => path.delete_prefix('repos/'), 'archived' => false }
    end
  end

  def test_organization_repositories_use_their_organization_token
    api = OrganizationAPI.new
    reconciler = RecordingReconciler.new(ScopeAPI.new, owner: 'crmne', templates: '.', dry_run: true,
                                                       organization_apis: { 'berlinrb' => api })

    output, = capture_io { reconciler.run }

    assert_equal %w[crmne/public crmne/private crmne/fork], reconciler.names
    assert_includes api.reads, 'repos/berlinrb/berlinrb.org'
    assert_includes output, 'across 4 repositories'
  end

  def test_organization_repositories_are_skipped_without_a_token
    reconciler = RecordingReconciler.new(ScopeAPI.new, owner: 'crmne', templates: '.', dry_run: true)

    output, error = capture_io { reconciler.run }

    assert_includes error, 'Skipped berlinrb repositories: no BERLINRB_POLICY_TOKEN'
    assert_includes output, 'across 3 repositories'
  end

  def test_organization_tokens_must_belong_to_the_owner
    api = OrganizationAPI.new(login: 'someone')
    reconciler = RecordingReconciler.new(ScopeAPI.new, owner: 'crmne', templates: '.', dry_run: true,
                                                       organization_apis: { 'berlinrb' => api })

    _output, error = capture_io { reconciler.run }

    assert_equal ['user'], api.reads
    assert_includes error, 'Skipped berlinrb repositories: Token must belong to the repository owner'
  end

  def test_organization_apis_come_from_each_organization_token
    assert_empty ReconcileRepositories.organization_apis({})
    assert_equal ['berlinrb'], ReconcileRepositories.organization_apis({ 'BERLINRB_POLICY_TOKEN' => 'token' }).keys
  end

  def test_ruleset_permission_failure_skips_only_the_ruleset
    api = Object.new
    api.define_singleton_method(:all) { |_path| raise GitHub::Error, 'GitHub returned HTTP 403' }
    reconciler = ReconcileRepositories.new(api, owner: 'crmne', templates: '.', dry_run: true)

    _output, error = capture_io { assert_equal 0, reconciler.send(:reconcile_ruleset, 'crmne/private', '[private repository]') }

    assert_includes error, 'Skipped [private repository] linear-history ruleset'
  end

  TEMPLATES = File.expand_path('../templates', __dir__)

  class FilesAPI
    attr_reader :writes, :blobs, :trees, :reads

    def initialize(files)
      @files = files
      @writes = []
      @blobs = []
      @trees = []
      @reads = []
    end

    def get(path)
      @reads << path
      case path
      when %r{/git/ref/heads/main\z} then { 'object' => { 'sha' => 'head' } }
      when %r{/git/commits/head\z} then { 'tree' => { 'sha' => 'base' } }
      when %r{/contents/(.+)\?ref=head\z}
        text = @files[Regexp.last_match(1)]
        raise GitHub::Error, 'GitHub returned HTTP 404' if text.nil?
        return text.map { |name| { 'type' => 'file', 'name' => name } } if text.is_a?(Array)

        { 'type' => 'file', 'encoding' => 'base64', 'content' => [text].pack('m') }
      else raise "unexpected GET #{path}"
      end
    end

    def all(_path)
      []
    end

    def post(path, body)
      @writes << path
      case path
      when %r{/git/blobs\z}
        @blobs << body.fetch(:content)
        { 'sha' => "blob#{@blobs.size}" }
      when %r{/git/trees\z}
        @trees << body
        { 'sha' => 'tree' }
      when %r{/git/commits\z} then { 'sha' => 'commit' }
      else {}
      end
    end

    %i[put patch delete].each do |verb|
      define_method(verb) { |path, *_| @writes << "#{verb} #{path}" }
    end
  end

  COMPLETE = {
    '.github/copilot-instructions.md' => "copilot\n",
    '.github/triage.yml' => "triage\n",
    '.github/FUNDING.yml' => "github: crmne\npatreon: crmne\n",
    '.coderabbit.yaml' => File.read(File.join(TEMPLATES, 'coderabbit.yaml')),
    'renovate.json' => File.read(File.join(TEMPLATES, 'renovate.json'))
  }.freeze
  REPO = { 'full_name' => 'crmne/project', 'default_branch' => 'main' }.freeze

  def reconcile_files(files, dry_run: false)
    api = FilesAPI.new(COMPLETE.merge(files))
    reconciler = ReconcileRepositories.new(api, owner: 'crmne', templates: TEMPLATES, dry_run: dry_run)
    output, error = capture_io { @changes = reconciler.send(:reconcile_files, REPO) }
    [api, output, error]
  end

  def guidance
    File.read(File.join(TEMPLATES, ReconcileRepositories::RELEASE_NOTES_TEMPLATE)).strip
  end

  def test_agents_template_contains_release_notes_guidance
    template = File.read(File.join(TEMPLATES, 'AGENTS.md'))

    assert_includes template, managed_block
    assert_includes guidance, '## Releases'
    assert_includes guidance, 'applies only when this repository publishes'
    assert_includes guidance, 'previous two stable'
    assert_includes guidance, 'If there are fewer'
    assert_includes guidance, '**Full changelog**:'
    refute_includes guidance, "\u2014"
  end

  def managed_block(guidance_text = guidance)
    "#{ReconcileRepositories::RELEASE_NOTES_MARKER}\n#{guidance_text}\n#{ReconcileRepositories::RELEASE_NOTES_END_MARKER}\n"
  end

  def test_guidance_names_every_common_publishing_path
    %w[body_path --notes-file --release-notes].each { |path| assert_includes guidance, path }
  end

  def test_current_guidance_is_not_listed_as_a_previous_version
    digest = Digest::SHA256.hexdigest(guidance)

    refute_includes ReconcileRepositories::PREVIOUS_RELEASE_NOTES_DIGESTS, digest
  end

  def pull_request_rules
    File.read(File.join(TEMPLATES, ReconcileRepositories::PULL_REQUESTS_TEMPLATE)).strip
  end

  def pull_requests_block(rules = pull_request_rules)
    "#{ReconcileRepositories::PULL_REQUESTS_MARKER}\n#{rules}\n#{ReconcileRepositories::PULL_REQUESTS_END_MARKER}\n"
  end

  # The file as the reconciler leaves it once the pull request rules follow.
  def with_rules(text, newline = "\n")
    "#{text.rstrip}#{newline}#{newline}#{pull_requests_block.gsub("\n", newline)}"
  end

  def test_agents_template_contains_pull_request_rules
    template = File.read(File.join(TEMPLATES, 'AGENTS.md'))

    assert_includes template, pull_requests_block
    assert_includes pull_request_rules, '## Pull requests'
    assert_includes pull_request_rules, 'pull request description or its comments'
    assert_includes pull_request_rules, '`github.com/crmne/`'
    assert_includes pull_request_rules, "contributor's fork"
    assert_includes pull_request_rules, 'explicit approval'
    refute_includes pull_request_rules, "—"
  end

  def test_current_pull_request_rules_are_not_listed_as_a_previous_version
    refute_includes ReconcileRepositories::PREVIOUS_PULL_REQUESTS_DIGESTS, Digest::SHA256.hexdigest(pull_request_rules)
  end

  def test_appends_the_account_sections_to_an_existing_agents_file
    api, = reconcile_files({ 'AGENTS.md' => "# Project\n\nKeep it small.\n\n" })

    assert_equal 1, @changes
    assert_equal 1, api.blobs.size
    appended = api.blobs.first
    assert_equal "# Project\n\nKeep it small.\n\n#{managed_block}\n#{pull_requests_block}", appended
    assert_equal [{ path: 'AGENTS.md', mode: '100644', type: 'blob', sha: 'blob1' }], api.trees.first.fetch(:tree)
  end

  def test_keeps_windows_line_endings_when_appending
    api, = reconcile_files({ 'AGENTS.md' => "# Project\r\n" })

    refute_match(/[^\r]\n/, api.blobs.first)
  end

  def test_skips_agents_files_that_already_have_release_guidance
    [
      "# Guide\n\n## Releases\n\nA release is not the tag alone.\n",
      "# Guide\n\n## Releasing\n\nTag from main.\n",
      "# Guide\n\nRead the previous releases before writing release notes.\n",
      "# Guide\n\n#{managed_block}\n## Communication\n"
    ].each do |agents|
      api, output = reconcile_files({ 'AGENTS.md' => with_rules(agents) })

      assert_equal 0, @changes, agents
      assert_empty api.writes, agents
      assert_empty output, agents
    end
  end

  def test_appends_pull_request_rules_beside_a_repositorys_own_release_guidance
    agents = "# Guide\n\n## Releases\n\nA release is not the tag alone.\n"
    api, = reconcile_files({ 'AGENTS.md' => agents })

    assert_equal [with_rules(agents)], api.blobs
  end

  def test_pull_request_rules_do_not_count_as_release_guidance
    api, = reconcile_files({ 'AGENTS.md' => "# Project\n\n#{pull_requests_block}" })

    assert_equal ["# Project\n\n#{pull_requests_block}\n#{managed_block}"], api.blobs
  end

  def test_reports_and_keeps_locally_edited_pull_request_rules
    edited = pull_requests_block(pull_request_rules.sub('as a blocker', 'as a concern'))
    api, output, error = reconcile_files({ 'AGENTS.md' => "# Guide\n\n#{managed_block}\n#{edited}" })

    assert_equal 0, @changes
    assert_empty api.writes
    assert_empty output
    assert_equal "Skipped crmne/project AGENTS.md pull request rules: edited locally\n", error
  end

  # The appended form deployed before the end marker existed: the block runs
  # to the end of the file.
  def legacy_block(version)
    "#{ReconcileRepositories::RELEASE_NOTES_MARKER}\n#{previous_guidance(version)}\n"
  end

  def previous_guidance(version)
    File.read(File.expand_path("fixtures/release-notes-guidance-#{version}.md", __dir__)).strip
  end

  def test_fixtures_cover_every_previous_guidance_digest
    digests = %w[v1 v2 v3].map { |version| Digest::SHA256.hexdigest(previous_guidance(version)) }

    assert_equal ReconcileRepositories::PREVIOUS_RELEASE_NOTES_DIGESTS, digests
  end

  def test_replaces_every_unedited_legacy_block_with_the_current_guidance
    %w[v1 v2 v3].each do |version|
      api, = reconcile_files({ 'AGENTS.md' => "# Project\n\n#{legacy_block(version)}" })

      assert_equal 1, @changes, version
      assert_equal [with_rules("# Project\n\n#{managed_block}")], api.blobs, version
    end
  end

  def test_replaces_an_unedited_block_in_place_and_keeps_what_follows
    agents = "# Guide\n\n#{managed_block(previous_guidance('v3'))}\n## Communication\n\nBe brief.\n"
    api, = reconcile_files({ 'AGENTS.md' => agents })

    assert_equal [with_rules("# Guide\n\n#{managed_block}\n## Communication\n\nBe brief.\n")], api.blobs
  end

  def test_upgrades_a_current_legacy_block_by_adding_the_end_marker
    api, = reconcile_files({ 'AGENTS.md' => "# Project\n\n#{ReconcileRepositories::RELEASE_NOTES_MARKER}\n#{guidance}\n" })

    assert_equal [with_rules("# Project\n\n#{managed_block}")], api.blobs
  end

  def test_replaces_windows_line_ending_blocks_without_mixing_line_endings
    agents = "# Project\n\n#{legacy_block('v3')}".gsub("\n", "\r\n")
    api, = reconcile_files({ 'AGENTS.md' => agents })

    assert_equal [with_rules("# Project\n\n#{managed_block}".gsub("\n", "\r\n"), "\r\n")], api.blobs
  end

  def test_reports_and_keeps_locally_edited_blocks
    [
      "# Guide\n\n#{ReconcileRepositories::RELEASE_NOTES_MARKER}\nEdited by hand.\n",
      "# Guide\n\n#{legacy_block('v3')}\n## Local notes\n",
      "# Guide\n\n#{managed_block(previous_guidance('v3').sub('Never use', 'Avoid'))}"
    ].each do |agents|
      api, output, error = reconcile_files({ 'AGENTS.md' => with_rules(agents) })

      assert_equal 0, @changes, agents
      assert_empty api.writes, agents
      assert_empty output, agents
      assert_equal "Skipped crmne/project AGENTS.md release notes: edited locally\n", error, agents
    end
  end

  def test_missing_files_and_release_notes_share_one_commit
    api, = reconcile_files({
      'AGENTS.md' => "# Project\n",
      '.github/triage.yml' => nil,
      '.github/dependabot.yml' => "version: 2\n"
    })

    assert_equal 1, @changes
    assert_equal 1, api.writes.count { |path| path.end_with?('/git/commits') }
    assert_equal 1, api.writes.count { |path| path.end_with?('/pulls') }
    paths = api.trees.first.fetch(:tree).map { |entry| entry.fetch(:path) }
    assert_equal ['.github/triage.yml', 'AGENTS.md', '.github/dependabot.yml'], paths
  end

  def test_new_agents_file_uses_the_template_without_appending_twice
    api, = reconcile_files({ 'AGENTS.md' => nil })

    assert_equal [File.read(File.join(TEMPLATES, 'AGENTS.md'))], api.blobs
  end

  def test_reads_every_file_at_the_commit_the_proposal_builds_on
    api, = reconcile_files({ 'AGENTS.md' => "# Project\n" })

    contents = api.reads.grep(%r{/contents/})
    refute_empty contents
    assert(contents.all? { |path| path.end_with?('?ref=head') })
  end

  # Every other managed file is current, so only the change under test shows.
  def reconcile_current(files)
    reconcile_files({ 'AGENTS.md' => File.read(File.join(TEMPLATES, 'AGENTS.md')) }.merge(files))
  end

  def previous_workflow(version)
    File.read(File.expand_path("fixtures/issue-assessment-#{version}.yml", __dir__))
  end

  def previous_board(version)
    File.read(File.expand_path("fixtures/board-v#{version}.yml", __dir__))
  end

  def previous_coderabbit(version)
    File.read(File.expand_path("fixtures/coderabbit-#{version}.yaml", __dir__))
  end

  def test_fixtures_cover_every_previous_template_digest
    coderabbits = %w[v1 v2].map { |version| Digest::SHA256.hexdigest(previous_coderabbit(version).strip) }

    assert_equal coderabbits, ReconcileRepositories::PREVIOUS_TEMPLATE_DIGESTS.fetch('.coderabbit.yaml')
    renovate = Digest::SHA256.hexdigest(File.read(File.expand_path('fixtures/renovate-v1.json', __dir__)).strip)
    assert_equal [renovate], ReconcileRepositories::PREVIOUS_TEMPLATE_DIGESTS.fetch('renovate.json')
    refute_includes coderabbits, Digest::SHA256.hexdigest(File.read(File.join(TEMPLATES, 'coderabbit.yaml')).strip)
  end

  def test_fixtures_cover_every_retired_workflow_digest
    workflows = (1..11).map { |version| Digest::SHA256.hexdigest(previous_workflow("v#{version}").strip) }

    assert_equal workflows, ReconcileRepositories::RETIRED_WORKFLOW_DIGESTS.fetch('.github/workflows/issue-assessment.yml')
    boards = (1..5).map { |version| Digest::SHA256.hexdigest(previous_board(version).strip) }
    assert_equal boards, ReconcileRepositories::RETIRED_WORKFLOW_DIGESTS.fetch('.github/workflows/board.yml')
  end

  def test_removes_every_unedited_board_workflow
    (1..5).each do |version|
      api, = reconcile_current({ '.github/workflows/board.yml' => previous_board(version) })

      assert_equal [{ path: '.github/workflows/board.yml', mode: '100644', type: 'blob', sha: nil }],
                   api.trees.first.fetch(:tree), version
      assert_empty api.blobs, version
    end
  end

  def test_removes_a_board_workflow_saved_with_windows_line_endings
    api, = reconcile_current({ '.github/workflows/board.yml' => previous_board(5).gsub("\n", "\r\n") })

    assert_equal ['.github/workflows/board.yml'], api.trees.first.fetch(:tree).map { |entry| entry.fetch(:path) }
  end

  def test_reports_and_keeps_a_locally_edited_board_workflow
    api, output, error = reconcile_current({ '.github/workflows/board.yml' => "#{previous_board(5)}# Ours\n" })

    assert_equal 0, @changes
    assert_empty api.writes
    assert_empty output
    assert_equal "Skipped crmne/project board.yml: edited locally\n", error
  end

  def test_removes_both_retired_workflows_in_one_pull_request
    api, = reconcile_current({ '.github/workflows/board.yml' => previous_board(5),
                               '.github/workflows/issue-assessment.yml' => previous_workflow('v11') })

    assert_equal 1, api.trees.size
    assert_equal %w[.github/workflows/issue-assessment.yml .github/workflows/board.yml],
                 api.trees.first.fetch(:tree).map { |entry| entry.fetch(:path) }
  end

  def test_nothing_distributes_the_board_workflow
    refute_path_exists File.join(TEMPLATES, 'board.yml')
    refute ReconcileRepositories::MANAGED_FILES.key?('.github/workflows/board.yml')
  end

  def test_removes_every_unedited_assessment_workflow
    (1..11).each do |version|
      api, = reconcile_current({ '.github/workflows/issue-assessment.yml' => previous_workflow("v#{version}") })

      assert_equal [{ path: '.github/workflows/issue-assessment.yml', mode: '100644', type: 'blob', sha: nil }],
                   api.trees.first.fetch(:tree), version
    end
  end

  def test_removes_a_workflow_saved_without_a_final_newline
    api, = reconcile_current({ '.github/workflows/issue-assessment.yml' => previous_workflow('v1').chomp })

    assert_equal 1, api.trees.size
  end

  def test_private_repositories_lose_the_workflow_too
    api = FilesAPI.new(COMPLETE.merge('AGENTS.md' => File.read(File.join(TEMPLATES, 'AGENTS.md')),
                                      '.github/workflows/issue-assessment.yml' => previous_workflow('v11')))
    reconciler = ReconcileRepositories.new(api, owner: 'crmne', templates: TEMPLATES, dry_run: false)
    capture_io { reconciler.send(:reconcile_files, REPO.merge('private' => true)) }

    assert_equal ['.github/workflows/issue-assessment.yml'], api.trees.first.fetch(:tree).map { |entry| entry.fetch(:path) }
  end

  def test_private_repositories_lose_the_board_workflow_too
    api = FilesAPI.new(COMPLETE.merge('AGENTS.md' => File.read(File.join(TEMPLATES, 'AGENTS.md')),
                                      '.github/workflows/board.yml' => previous_board(5)))
    reconciler = ReconcileRepositories.new(api, owner: 'crmne', templates: TEMPLATES, dry_run: false)
    capture_io { reconciler.send(:reconcile_files, REPO.merge('private' => true)) }

    assert_equal ['.github/workflows/board.yml'], api.trees.first.fetch(:tree).map { |entry| entry.fetch(:path) }
  end

  def test_reports_and_keeps_a_locally_edited_workflow
    edited = previous_workflow('v1').sub('timeout-minutes: 5', 'timeout-minutes: 9')
    api, output, error = reconcile_current({ '.github/workflows/issue-assessment.yml' => edited })

    assert_equal 0, @changes
    assert_empty api.writes
    assert_empty output
    assert_equal "Skipped crmne/project issue-assessment.yml: edited locally\n", error
  end

  def test_stops_opening_pull_requests_at_the_limit
    api = FilesAPI.new(COMPLETE.merge('AGENTS.md' => File.read(File.join(TEMPLATES, 'AGENTS.md')), '.coderabbit.yaml' => nil))
    reconciler = ReconcileRepositories.new(api, owner: 'crmne', templates: TEMPLATES, dry_run: false, pull_request_limit: 1)
    _output, error = capture_io { 2.times { reconciler.send(:reconcile_files, REPO) } }

    assert_equal 1, api.trees.size
    assert_includes error, 'limit of 1 a run reached'
  end

  def test_repositories_without_the_workflows_get_none
    api, = reconcile_current({})

    assert_empty api.trees
    assert_equal 0, @changes
  end

  def test_repositories_with_workflows_get_the_workflow_audit
    api, = reconcile_current({ '.github/workflows' => %w[test.yml release.yaml] })

    assert_equal 1, @changes
    assert_equal ['.github/workflows/zizmor.yml'], api.trees.first.fetch(:tree).map { |entry| entry.fetch(:path) }
    assert_equal [File.read(File.join(TEMPLATES, 'zizmor.yml'))], api.blobs
  end

  def test_repositories_that_already_audit_their_workflows_keep_their_own
    %w[zizmor.yml actions-zizmor.yaml].each do |audit|
      api, = reconcile_current({ '.github/workflows' => ['test.yml', audit] })

      assert_empty api.trees, audit
    end
  end

  def test_a_workflows_folder_without_workflows_gets_no_audit
    api, = reconcile_current({ '.github/workflows' => %w[README.md actions.lock] })

    assert_empty api.trees
  end

  def test_the_workflow_audit_pins_its_actions_and_holds_no_credentials
    workflow = YAML.safe_load(File.read(File.join(TEMPLATES, 'zizmor.yml')))
    steps = workflow.dig('jobs', 'zizmor', 'steps')

    assert_equal({}, workflow.fetch('permissions'))
    assert(steps.all? { |step| step.fetch('uses').match?(/@\h{40}\z/) })
    assert_equal false, steps.first.dig('with', 'persist-credentials')
  end

  def test_this_repository_runs_the_workflow_audit_it_distributes
    own = File.read(File.expand_path('../.github/workflows/zizmor.yml', __dir__))

    assert_equal File.read(File.join(TEMPLATES, 'zizmor.yml')), own
  end

  def account_policy
    "duplicates: close\nclosing: auto\nlabels:\n  bug: A problem.\ninstructions: |\n  Be brief.\n\n" \
      "pull_requests:\n  reviews: copilot\n  out_of_scope: close\n\n" \
      "board:\n  project: https://github.com/users/crmne/projects/1\n  maintainer: crmne\n"
  end

  def test_moves_a_policy_onto_the_account_policy_and_drops_what_it_repeats
    api, = reconcile_current({ '.github/triage.yml' => account_policy })

    assert_equal ["extends: crmne/github-automation:triage/account.yml\nlabels:\n  bug: A problem.\n" \
                  "instructions: |\n  Be brief.\n"], api.blobs
  end

  def test_keeps_settings_a_repository_changed
    policy = "closing: suggest\nlabels: {}\npull_requests:\n  review_min_lines: 50\n  out_of_scope: suggest\n" \
             "board:\n  project: https://github.com/orgs/acme/projects/2\n"
    api, = reconcile_current({ '.github/triage.yml' => policy })

    merged = YAML.safe_load(api.blobs.first)
    assert_equal 'crmne/github-automation:triage/account.yml', merged.fetch('extends')
    assert_equal 'suggest', merged.fetch('closing')
    assert_equal 'suggest', merged.dig('pull_requests', 'out_of_scope')
    assert_equal 'https://github.com/orgs/acme/projects/2', merged.dig('board', 'project')
  end

  def test_leaves_a_policy_already_on_the_account_policy
    policy = "extends: crmne/github-automation:triage/account.yml\nlabels: {}\n"
    api, = reconcile_current({ '.github/triage.yml' => policy })

    assert_equal 0, @changes
    assert_empty api.writes
  end

  def test_still_drops_the_instruction_to_leave_closure_to_the_maintainer
    policy = "extends: crmne/github-automation:triage/account.yml\ninstructions: |\n  Ask for one fact. Leave " \
             "uncertain diagnoses, product decisions,\n  duplicate detection, and closure to a maintainer.\n"
    api, = reconcile_current({ '.github/triage.yml' => policy })

    assert_equal "Ask for one fact. Leave uncertain diagnoses and product decisions to the maintainer.\n",
                 YAML.safe_load(api.blobs.first).fetch('instructions')
  end

  def test_account_policy_holds_the_account_settings
    account = YAML.safe_load_file(File.expand_path('../triage/account.yml', __dir__))

    assert_equal 'close', account.fetch('duplicates')
    assert_equal 'auto', account.fetch('closing')
    assert_equal 'private', account.dig('pull_requests', 'reviews')
    assert_equal 'crmne', account.dig('board', 'maintainer')
  end

  def test_reports_an_invalid_policy_instead_of_changing_it
    _api, _output, error = reconcile_current({ '.github/triage.yml' => "labels: [unclosed\n" })

    assert_equal 0, @changes
    assert_includes error, 'not valid YAML'
  end

  def test_new_repositories_get_a_policy_on_the_account_policy
    api, = reconcile_current({ '.github/triage.yml' => nil })

    paths = api.trees.first.fetch(:tree).map { |entry| entry.fetch(:path) }
    assert_equal ['.github/triage.yml'], paths
    policy = YAML.safe_load(File.read(File.join(TEMPLATES, 'triage.yml')))
    assert_equal 'crmne/github-automation:triage/account.yml', policy.fetch('extends')
    refute policy.key?('board')
  end

  def test_adds_a_coderabbit_configuration_that_approves_clean_pull_requests
    api, = reconcile_current({ '.coderabbit.yaml' => nil })

    assert_equal ['.coderabbit.yaml'], api.trees.first.fetch(:tree).map { |entry| entry.fetch(:path) }
    reviews = YAML.safe_load(api.blobs.first).fetch('reviews')
    assert_equal 'chill', reviews.fetch('profile')
    assert_equal true, reviews.fetch('request_changes_workflow')
  end

  def test_coderabbit_checks_pull_requests_for_review_evidence_and_dependency_sources
    checks = YAML.safe_load_file(File.join(TEMPLATES, 'coderabbit.yaml')).dig('reviews', 'pre_merge_checks', 'custom_checks')

    assert_equal ['Review evidence stays out of the repository', 'Dependencies from sources the maintainer controls'],
                 checks.map { |check| check.fetch('name') }
    checks.each do |check|
      assert_equal 'error', check.fetch('mode')
      assert_operator check.fetch('name').length, :<=, 50
      refute_includes check.fetch('instructions'), "—"
    end
    assert_includes checks.last.fetch('instructions'), 'github.com/crmne/'
  end

  def test_upgrades_an_unedited_coderabbit_configuration
    %w[v1 v2].each do |version|
      api, = reconcile_current({ '.coderabbit.yaml' => previous_coderabbit(version) })

      assert_equal [File.read(File.join(TEMPLATES, 'coderabbit.yaml'))], api.blobs, version
    end
  end

  def test_points_renovates_onboarding_configuration_at_the_account_policy
    onboarding = File.read(File.expand_path('fixtures/renovate-v1.json', __dir__))
    api, = reconcile_current({ 'renovate.json' => onboarding })

    assert_equal [File.read(File.join(TEMPLATES, 'renovate.json'))], api.blobs
  end

  def test_keeps_a_repositorys_own_renovate_configuration
    reconcile_current({ 'renovate.json' => %({"extends": ["config:recommended"], "timezone": "Europe/Berlin"}\n) })

    assert_equal 0, @changes
  end

  def test_keeps_an_existing_coderabbit_configuration
    api, _output, error = reconcile_current({ '.coderabbit.yaml' => "reviews:\n  profile: assertive\n" })

    assert_equal 0, @changes
    assert_empty api.writes
    assert_equal "Skipped crmne/project .coderabbit.yaml: edited locally\n", error
  end

  def test_organization_repositories_get_no_owner_funding
    api = FilesAPI.new(COMPLETE.merge('AGENTS.md' => File.read(File.join(TEMPLATES, 'AGENTS.md')),
                                      '.github/FUNDING.yml' => nil, '.coderabbit.yaml' => nil))
    reconciler = ReconcileRepositories.new(api, owner: 'crmne', templates: TEMPLATES, dry_run: false)
    capture_io { reconciler.send(:reconcile_files, REPO.merge('full_name' => 'berlinrb/berlinrb.org')) }

    assert_equal ['.coderabbit.yaml'], api.trees.first.fetch(:tree).map { |entry| entry.fetch(:path) }
  end

  def test_adds_patreon_to_a_funding_file_and_keeps_its_entries
    api, = reconcile_current({ '.github/FUNDING.yml' => "github: [crmne]\nbuy_me_a_coffee: crmne\n" })

    assert_equal ['.github/FUNDING.yml'], api.trees.first.fetch(:tree).map { |entry| entry.fetch(:path) }
    assert_equal "github: [crmne]\nbuy_me_a_coffee: crmne\npatreon: crmne\n", api.blobs.first
  end

  def test_fills_the_empty_patreon_line_of_githubs_funding_template
    template = "# These are supported funding model platforms\n\ngithub: [crmne] # Replace with up to 4\n" \
               "patreon: # Replace with a single Patreon username\nko_fi: # Replace with a single Ko-fi username\n"
    api, = reconcile_current({ '.github/FUNDING.yml' => template })

    assert_equal template.sub('patreon: # Replace with a single Patreon username', 'patreon: crmne'), api.blobs.first
  end

  def test_keeps_windows_line_endings_when_adding_patreon
    api, = reconcile_current({ '.github/FUNDING.yml' => "github:\r\n  - crmne\r\n" })

    assert_equal "github:\r\n  - crmne\r\npatreon: crmne\r\n", api.blobs.first
  end

  def test_leaves_a_funding_file_that_names_a_patreon_page
    api, = reconcile_current({ '.github/FUNDING.yml' => "github: crmne\npatreon: someone\n" })

    assert_equal 0, @changes
    assert_empty api.writes
  end

  def test_reports_an_invalid_funding_file_instead_of_changing_it
    _api, _output, error = reconcile_current({ '.github/FUNDING.yml' => "github: [unclosed\n" })

    assert_equal 0, @changes
    assert_includes error, 'FUNDING.yml: not valid YAML'
  end

  def test_organization_repositories_get_no_patreon
    api = FilesAPI.new(COMPLETE.merge('AGENTS.md' => File.read(File.join(TEMPLATES, 'AGENTS.md')),
                                      '.github/FUNDING.yml' => "github: berlinrb\n"))
    reconciler = ReconcileRepositories.new(api, owner: 'crmne', templates: TEMPLATES, dry_run: false)
    capture_io { reconciler.send(:reconcile_files, REPO.merge('full_name' => 'berlinrb/berlinrb.org')) }

    assert_empty api.writes
  end

  def test_new_funding_files_name_github_sponsors_and_patreon
    funding = YAML.safe_load_file(File.join(TEMPLATES, 'FUNDING.yml'))

    assert_equal({ 'github' => ['crmne'], 'patreon' => 'crmne' }, funding)
  end

  def test_dry_run_reports_agents_sections_without_writing
    api, output = reconcile_files({ 'AGENTS.md' => "# Project\n", '.github/triage.yml' => nil }, dry_run: true)

    assert_equal 1, @changes
    assert_empty api.writes
    assert_includes output, 'policy pull request (.github/triage.yml, AGENTS.md release notes, AGENTS.md pull request rules)'
  end

  class RepositoryAPI
    attr_reader :calls

    def initialize(security_fixes: { 'enabled' => true }, subscription: { 'subscribed' => false })
      @calls = []
      @security_fixes = security_fixes
      @subscription = subscription
    end

    def get(path)
      @calls << "GET #{path}"
      case path
      when %r{/subscription\z}
        raise GitHub::Error, 'GitHub returned HTTP 404' if @subscription == :not_found
        raise GitHub::Error, 'GitHub returned HTTP 403' if @subscription == :forbidden

        @subscription
      when %r{/vulnerability-alerts\z} then raise GitHub::Error, 'GitHub returned HTTP 404'
      when %r{/automated-security-fixes\z}
        raise GitHub::Error, 'GitHub returned HTTP 404' if @security_fixes == :not_found

        @security_fixes
      when %r{/git/ref/heads/main\z} then { 'object' => { 'sha' => 'head' } }
      when %r{/contents/} then raise GitHub::Error, 'GitHub returned HTTP 404'
      else raise "unexpected GET #{path}"
      end
    end

    def all(path)
      @calls << "GET #{path}"
      []
    end

    %i[post put patch delete].each do |verb|
      define_method(verb) { |path, *_| @calls << "#{verb.upcase} #{path}" }
    end
  end

  def reconcile_repository(fork:, dry_run:, name: 'project', security_fixes: { 'enabled' => true },
                           subscription: { 'subscribed' => false })
    api = RepositoryAPI.new(security_fixes: security_fixes, subscription: subscription)
    repo = { 'full_name' => "crmne/#{name}", 'name' => name, 'default_branch' => 'main', 'size' => 10, 'fork' => fork }
    reconciler = ReconcileRepositories.new(api, owner: 'crmne', templates: TEMPLATES, dry_run: dry_run)
    output, = capture_io { reconciler.send(:reconcile, repo) }
    [api.calls, output]
  end

  def test_an_owned_fork_gets_the_full_policy
    calls, output = reconcile_repository(fork: true, dry_run: true, name: 'ArduinoTec-Pedals')
    assert calls.none? { |method, _path| method == :patch }, 'dry run changes nothing'
    assert_includes output, 'crmne/ArduinoTec-Pedals: repository settings'
    assert_includes output, 'crmne/ArduinoTec-Pedals: linear default-branch history'
  end

  def test_forks_get_only_watching_and_security_alert_settings
    calls, output = reconcile_repository(fork: true, dry_run: false)

    assert_equal [
      'PUT repos/crmne/project/subscription',
      'PUT repos/crmne/project/vulnerability-alerts',
      'DELETE repos/crmne/project/automated-security-fixes'
    ], calls.grep_v(/\AGET /)
    assert_empty calls.grep(%r{/rulesets|/contents/|/git/|/pulls})
    refute_includes output, 'repository settings'
    refute_includes output, 'policy pull request'
  end

  def test_watches_repositories_github_reports_as_not_watched_with_404
    calls, output = reconcile_repository(fork: true, dry_run: false, subscription: :not_found)

    assert_includes calls, 'PUT repos/crmne/project/subscription'
    assert_includes calls, 'PUT repos/crmne/project/vulnerability-alerts'
    refute_includes output, 'Skipped'
  end

  def test_a_token_that_cannot_manage_watching_skips_only_watching
    calls, = reconcile_repository(fork: true, dry_run: false, subscription: :forbidden)

    refute_includes calls, 'PUT repos/crmne/project/subscription'
    assert_includes calls, 'PUT repos/crmne/project/vulnerability-alerts'
  end

  def test_leaves_watched_repositories_alone
    calls, = reconcile_repository(fork: true, dry_run: false, subscription: { 'subscribed' => true, 'ignored' => false })

    refute_includes calls, 'PUT repos/crmne/project/subscription'
  end

  def test_leaves_security_update_pull_requests_alone_when_already_disabled
    [{ 'enabled' => false, 'paused' => false }, :not_found].each do |status|
      calls, output = reconcile_repository(fork: true, dry_run: false, security_fixes: status)

      refute_includes calls, 'DELETE repos/crmne/project/automated-security-fixes', status.inspect
      refute_includes output, 'disable Dependabot security pull requests', status.inspect
    end
  end

  def test_disables_security_update_pull_requests_unless_reported_disabled
    [{ 'enabled' => true }, {}, nil].each do |status|
      calls, = reconcile_repository(fork: true, dry_run: false, security_fixes: status)

      assert_includes calls, 'DELETE repos/crmne/project/automated-security-fixes', status.inspect
    end
  end

  def test_source_repositories_get_settings_ruleset_and_policy_files
    _calls, output = reconcile_repository(fork: false, dry_run: true)

    assert_includes output, 'crmne/project: repository settings'
    assert_includes output, 'crmne/project: linear default-branch history'
    assert_includes output, 'crmne/project: policy pull request (AGENTS.md'
  end

  class SecurityAPI
    attr_reader :writes

    def initialize(reporting: false, setup: { 'state' => 'not-configured', 'languages' => ['ruby'] }, workflows: [], refuse: nil)
      @reporting = reporting
      @setup = setup
      @workflows = workflows
      @refuse = refuse
      @writes = []
    end

    def get(path)
      case path
      when %r{/private-vulnerability-reporting\z} then { 'enabled' => @reporting }
      when %r{/code-scanning/default-setup\z} then @setup
      when %r{/contents/\.github/workflows\?ref=main\z} then @workflows.map { |name| { 'type' => 'file', 'name' => name } }
      else raise "unexpected GET #{path}"
      end
    end

    %i[put patch].each do |verb|
      define_method(verb) do |path, body = nil|
        raise GitHub::Error, 'GitHub returned HTTP 403' if @refuse && path.end_with?(@refuse)

        @writes << [verb, path, body]
      end
    end
  end

  REPORTING_WRITE = [:put, 'repos/crmne/project/private-vulnerability-reporting', nil].freeze
  CODEQL_WRITE = [:patch, 'repos/crmne/project/code-scanning/default-setup', { state: 'configured' }].freeze

  def secret_scanning(scanning, push_protection)
    { 'secret_scanning' => { 'status' => scanning }, 'secret_scanning_push_protection' => { 'status' => push_protection } }
  end

  def reconcile_security(api, dry_run: false, **repo)
    repo = { 'full_name' => 'crmne/project', 'default_branch' => 'main', 'size' => 10, 'private' => false,
             'security_and_analysis' => secret_scanning('disabled', 'disabled') }.merge(repo.transform_keys(&:to_s))
    reconciler = ReconcileRepositories.new(api, owner: 'crmne', templates: TEMPLATES, dry_run: dry_run)
    capture_io { @changes = reconciler.send(:reconcile_security, repo, 'crmne/project', 'crmne/project') }
  end

  def test_public_repositories_get_every_free_security_feature
    api = SecurityAPI.new
    reconcile_security(api)

    secrets = { security_and_analysis: { 'secret_scanning' => { status: 'enabled' },
                                         'secret_scanning_push_protection' => { status: 'enabled' } } }
    assert_equal [REPORTING_WRITE, [:patch, 'repos/crmne/project', secrets], CODEQL_WRITE], api.writes
    assert_equal 3, @changes
  end

  def test_security_features_already_on_are_left_alone
    api = SecurityAPI.new(reporting: true, setup: { 'state' => 'configured', 'languages' => ['ruby'] })
    reconcile_security(api, security_and_analysis: secret_scanning('enabled', 'enabled'))

    assert_empty api.writes
    assert_equal 0, @changes
  end

  def test_only_the_missing_secret_scanning_feature_is_turned_on
    api = SecurityAPI.new
    reconcile_security(api, security_and_analysis: secret_scanning('enabled', 'disabled'))

    body = { security_and_analysis: { 'secret_scanning_push_protection' => { status: 'enabled' } } }
    assert_includes api.writes, [:patch, 'repos/crmne/project', body]
  end

  def test_an_unknown_secret_scanning_status_is_skipped_not_guessed
    api = SecurityAPI.new
    _output, error = reconcile_security(api, security_and_analysis: nil)

    assert_equal [REPORTING_WRITE, CODEQL_WRITE], api.writes
    assert_includes error, 'Skipped crmne/project secret scanning'
  end

  def test_code_scanning_needs_code_it_can_scan
    [{ setup: { 'state' => 'not-configured', 'languages' => [] } }, { setup: { 'state' => 'not-configured' } }].each do |state|
      api = SecurityAPI.new(**state)
      reconcile_security(api)
      refute_includes api.writes, CODEQL_WRITE
    end
    api = SecurityAPI.new
    reconcile_security(api, size: 0)
    refute_includes api.writes, CODEQL_WRITE
  end

  def test_a_repositorys_own_codeql_workflow_is_kept
    api = SecurityAPI.new(workflows: ['ci.yml', 'codeql.yml'])
    reconcile_security(api)

    refute_includes api.writes, CODEQL_WRITE
  end

  def test_one_refused_security_feature_does_not_stop_the_others
    api = SecurityAPI.new(refuse: 'private-vulnerability-reporting')
    _output, error = reconcile_security(api)

    assert_equal 2, @changes
    assert_includes api.writes, CODEQL_WRITE
    assert_includes error, 'Skipped crmne/project private vulnerability reporting: GitHub returned HTTP 403'
  end

  def test_a_security_dry_run_writes_nothing
    api = SecurityAPI.new
    output, = reconcile_security(api, dry_run: true)

    assert_empty api.writes
    assert_includes output, 'Would change crmne/project: CodeQL default setup'
  end

  def test_private_repositories_get_no_paid_security_features
    [{ 'private' => true }, {}].each do |visibility|
      api = RepositoryAPI.new
      repo = { 'full_name' => 'crmne/project', 'name' => 'project', 'default_branch' => 'main', 'size' => 10,
               'fork' => false }.merge(visibility)
      capture_io { ReconcileRepositories.new(api, owner: 'crmne', templates: TEMPLATES).send(:reconcile, repo) }

      assert_empty api.calls.grep(/private-vulnerability|code-scanning/)
    end
  end
end
