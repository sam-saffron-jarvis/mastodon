# frozen_string_literal: true

class ProcessLinksService < BaseService
  include Payloadable

  # Scan status for links to ActivityPub objects and attach them to statuses.
  def call(status)
    return unless status.local?

    previous = status.tagged_objects.to_a.dup.compact

    Status.write do |db|
      current = scan_text(db, status, previous)
      Posting::TaggedCollections.reconcile_scan(db, status, previous:, current:)
    end
  end

  private

  def scan_text(db, status, previous)
    urls = Extractor.extract_urls_with_indices(status.text).map { |entity| Addressable::URI.parse(entity[:url]).normalize }
    domains = urls.filter_map(&:host).uniq
    valid_domains = domains.empty? ? [] : Posting::TaggedCollections::Queries::KnownSearchableDomains.call(db, domains:)

    urls.each_with_object([]) do |url, current|
      object = ActivityPub::TagManager.instance.uri_to_resource(url.to_s, Collection)
      object ||= ResolveURLService.new.call(url.to_s) if valid_domains.include?(url.host)
      next unless object.is_a?(Collection)

      tag = previous.find { |link| link.object == object || link.uri == url.to_s }
      tag ||= current.find { |link| link.object == object || link.uri == url.to_s }
      tag ||= Posting::TaggedCollections.build(status, object)
      current << tag
    end
  end
end
