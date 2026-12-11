module RailsObserve
  module Toolkit
    # One time series. `labels` use the toolkit's vocabulary (endpoint, release, service, status), not
    # the backend's. `points` are [Time, Float] pairs; moments with no data (NaN) are left out, so a
    # gap means "no samples", not zero. `query` is the exact expression that produced it, so a finding
    # can cite it.
    MetricSeries = Data.define(:name, :labels, :points, :unit, :query, :url, :raw) do
      def values
        points.map(&:last)
      end

      def max
        values.max
      end

      def last
        points.last&.last
      end
    end

    # A release seen serving traffic. `first_seen_at` is when the release first showed up, to the
    # resolution of the query step; `before_window` means it was already running when the window began,
    # so the real start is earlier.
    Deploy = Data.define(:service, :release, :first_seen_at, :before_window, :resolution_seconds, :query, :url, :raw)
  end
end
