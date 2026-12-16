# A Ruby 4.0 image able to run Lobsters (libvips for ruby-vips, a compiler for the sqlite3 gem). Lobsters' own files are mounted, not copied.
FROM docker.io/library/ruby:4.0.10
RUN apt-get update -qq && apt-get install -y --no-install-recommends build-essential libjemalloc2 libvips libyaml-dev git curl \
  && rm -rf /var/lib/apt/lists/*
# Lobsters' tracked .bundle/config carries the sqlite3 compile flags; the Gemfile and lockfile are the lab's wrapper.
ENV BUNDLE_APP_CONFIG=/lobsters/.bundle BUNDLE_GEMFILE=/lab/Gemfile
WORKDIR /lobsters
