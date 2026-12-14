require "test_helper"

class GemspecTest < Minitest::Test
  GEM_ROOT = File.expand_path("..", __dir__)

  def load_spec
    Dir.chdir(GEM_ROOT) { Gem::Specification.load("rails-observe-toolkit.gemspec") }
  end

  def test_the_version_comes_from_the_code
    spec = load_spec

    assert_equal RailsObserve::Toolkit::VERSION, spec.version.to_s
  end

  def test_the_package_ships_the_license_the_changelog_and_the_executable
    spec = load_spec

    assert_includes spec.files, "LICENSE"
    assert_includes spec.files, "CHANGELOG.md"
    assert_includes spec.files, "exe/rails-observe"
    assert_equal [ "rails-observe" ], spec.executables
  end

  def test_the_package_ships_no_tests_evals_or_scratch_files
    spec = load_spec

    unwanted = spec.files.grep(%r{\A(test|evals|tmp)/|Gemfile|\.gem\z})

    assert_empty unwanted
  end

  def test_every_listed_file_exists
    spec = load_spec

    missing = spec.files.reject { |file| File.file?(File.join(GEM_ROOT, file)) }

    assert_empty missing
  end

  def test_rubygems_has_what_it_shows_on_the_gem_page
    spec = load_spec

    assert_equal "MIT", spec.license
    assert_match(%r{\Ahttps://github\.com/}, spec.homepage)
    assert_equal "true", spec.metadata["rubygems_mfa_required"]
    %w[source_code_uri changelog_uri bug_tracker_uri documentation_uri].each do |key|
      assert_match(%r{\Ahttps://}, spec.metadata[key], key)
    end
  end

  def test_the_changelog_has_an_entry_for_the_version
    version = RailsObserve::Toolkit::VERSION

    changelog = File.read(File.join(GEM_ROOT, "CHANGELOG.md"))

    assert_match(/^## #{Regexp.escape(version)}\b/, changelog)
  end

  def test_the_readme_has_no_relative_links_that_break_on_the_gem_page
    readme = File.read(File.join(GEM_ROOT, "README.md"))

    relative = readme.scan(/\]\((?!https?:|#|mailto:)([^)]+)\)/).flatten

    assert_empty relative
  end
end
