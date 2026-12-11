require "test_helper"
require "rails_observe/toolkit/cli"

class CliDurationTest < Minitest::Test
  Duration = RailsObserve::Toolkit::Cli::Duration
  Usage = RailsObserve::Toolkit::Cli::UsageError

  def test_parses_a_number_and_a_unit
    assert_equal 90, Duration.parse("90s")
    assert_equal 900, Duration.parse("15m")
    assert_equal 7_200, Duration.parse("2h")
    assert_equal 86_400, Duration.parse("1d")
  end

  def test_rejects_anything_else_with_a_message_that_shows_the_format
    [ "", "1", "h", "1.5h", "-1h", "1 h", "1H", "1w", nil, "0m" ].each do |bad|
      error = assert_raises(Usage, "expected #{bad.inspect} to be refused") { Duration.parse(bad) }

      assert_includes error.message, "duration"
    end
  end
end

class CliConfigTest < Minitest::Test
  Config = RailsObserve::Toolkit::Cli::Config
  Usage = RailsObserve::Toolkit::Cli::UsageError

  def in_dir(files = {})
    Dir.mktmpdir do |dir|
      files.each { |name, content| File.write(File.join(dir, name), content) }
      yield dir
    end
  end

  def full_yaml
    <<~YAML
      service: ecommerce
      backends:
        tempo:
          url: http://tempo:3200
          headers_env:
            X-Scope-OrgID: TEMPO_TENANT
        prometheus:
          url: http://prometheus:9090
      audit_log: tmp/audit.jsonl
      max_calls: 25
      read_timeout: 5
      trace_url_template: "http://grafana/t/{trace_id}"
    YAML
  end

  def test_reads_every_setting_from_the_file_in_the_working_directory
    in_dir(Config::FILENAME => full_yaml) do |dir|
      config = Config.load(env: { "TEMPO_TENANT" => "acme" }, cwd: dir)

      assert_equal [ "ecommerce", 25, 5, "http://grafana/t/{trace_id}" ], [ config.service, config.max_calls, config.read_timeout, config.trace_url_template ]
      assert_equal [ "http://tempo:3200", { "X-Scope-OrgID" => "acme" } ], [ config.tempo.url, config.tempo.headers ]
      assert_equal [ "http://prometheus:9090", {} ], [ config.prometheus.url, config.prometheus.headers ]
      assert_equal File.join(dir, "tmp/audit.jsonl"), config.audit_log_path # relative to the settings file
      assert_equal File.join(dir, Config::FILENAME), config.path
    end
  end

  def test_the_source_checkout_is_resolved_relative_to_the_settings_file_with_a_default_prefix
    in_dir(Config::FILENAME => "source_root: ../app\n") do |dir|
      config = Config.load(env: {}, cwd: dir)

      assert_equal File.expand_path("../app", dir), config.source_root
      assert_equal "/rails", config.source_path_prefix
    end
  end

  def test_the_path_prefix_can_be_set_and_must_be_absolute
    in_dir(Config::FILENAME => "source_path_prefix: /app\n") { |dir| assert_equal "/app", Config.load(env: {}, cwd: dir).source_path_prefix }
    [ "source_path_prefix: rails\n", "source_path_prefix: 5\n" ].each do |yaml|
      in_dir(Config::FILENAME => yaml) { |dir| assert_raises(Usage, "expected #{yaml.inspect} to be refused") { Config.load(env: {}, cwd: dir) } }
    end
  end

  def test_no_source_root_means_no_checkout
    in_dir { |dir| assert_nil Config.load(env: {}, cwd: dir).source_root }
  end

  def test_defaults_when_there_is_no_file_and_no_environment
    in_dir do |dir|
      config = Config.load(env: {}, cwd: dir)

      assert_nil config.path
      assert_nil config.tempo
      assert_nil config.prometheus
      assert_equal [ 40, 15 ], [ config.max_calls, config.read_timeout ]
    end
  end

  def test_the_environment_alone_can_configure_the_backends
    in_dir do |dir|
      config = Config.load(env: { "TEMPO_URL" => "http://t:1", "PROMETHEUS_URL" => "http://p:2" }, cwd: dir)

      assert_equal [ "http://t:1", "http://p:2" ], [ config.tempo.url, config.prometheus.url ]
    end
  end

  def test_environment_urls_override_the_file
    in_dir(Config::FILENAME => full_yaml) do |dir|
      config = Config.load(env: { "TEMPO_TENANT" => "x", "TEMPO_URL" => "http://override:3200", "PROMETHEUS_URL" => "  " }, cwd: dir)

      assert_equal "http://override:3200", config.tempo.url
      assert_equal "http://prometheus:9090", config.prometheus.url # a blank override is ignored
    end
  end

  def test_a_header_whose_environment_variable_is_not_set_is_an_error_naming_it
    in_dir(Config::FILENAME => full_yaml) do |dir|
      error = assert_raises(Usage) { Config.load(env: {}, cwd: dir) }

      assert_includes error.message, "TEMPO_TENANT"
      assert_includes error.message, "X-Scope-OrgID"
    end
  end

  def test_secrets_are_read_from_the_environment_and_not_kept_in_the_settings_object_as_file_text
    yaml = "backends:\n  prometheus:\n    url: http://p:9090\n    headers_env:\n      Authorization: PROM_AUTH\n"

    in_dir(Config::FILENAME => yaml) do |dir|
      config = Config.load(env: { "PROM_AUTH" => "Bearer s3cret" }, cwd: dir)

      assert_equal({ "Authorization" => "Bearer s3cret" }, config.prometheus.headers)
      refute_includes File.read(File.join(dir, Config::FILENAME)), "s3cret"
    end
  end

  def test_an_explicit_path_that_does_not_exist_is_an_error_but_a_missing_default_file_is_not
    in_dir do |dir|
      assert_raises(Usage) { Config.load(path: "nope.yml", env: {}, cwd: dir) }
      assert_nil Config.load(env: {}, cwd: dir).path
    end
  end

  def test_an_explicit_path_is_resolved_against_the_working_directory
    in_dir("custom.yml" => "service: custom\n") do |dir|
      assert_equal "custom", Config.load(path: "custom.yml", env: {}, cwd: dir).service
    end
  end

  def test_unknown_keys_are_refused_so_typos_do_not_pass_silently
    in_dir(Config::FILENAME => "servce: ecommerce\n") do |dir|
      error = assert_raises(Usage) { Config.load(env: {}, cwd: dir) }

      assert_includes error.message, "servce"
      assert_includes error.message, "known:"
    end
  end

  def test_unknown_backends_and_backend_keys_are_refused
    in_dir(Config::FILENAME => "backends:\n  datadog:\n    url: http://x\n") do |dir|
      assert_includes assert_raises(Usage) { Config.load(env: {}, cwd: dir) }.message, "datadog"
    end
    in_dir(Config::FILENAME => "backends:\n  tempo:\n    uri: http://x\n") do |dir|
      assert_includes assert_raises(Usage) { Config.load(env: {}, cwd: dir) }.message, "uri"
    end
  end

  def test_numbers_must_be_positive_integers
    [ "max_calls: 0", "max_calls: many", "read_timeout: -3", "max_calls: 2.5" ].each do |line|
      in_dir(Config::FILENAME => "#{line}\n") do |dir|
        assert_raises(Usage, "expected #{line.inspect} to be refused") { Config.load(env: {}, cwd: dir) }
      end
    end
  end

  def test_malformed_files_are_reported_with_their_name
    in_dir(Config::FILENAME => "service: [unclosed\n") { |dir| assert_includes assert_raises(Usage) { Config.load(env: {}, cwd: dir) }.message, Config::FILENAME }
    in_dir(Config::FILENAME => "- just\n- a list\n") { |dir| assert_includes assert_raises(Usage) { Config.load(env: {}, cwd: dir) }.message, "mapping" }
  end

  def test_an_empty_file_is_fine
    in_dir(Config::FILENAME => "") { |dir| assert_nil Config.load(env: {}, cwd: dir).service }
  end
end
