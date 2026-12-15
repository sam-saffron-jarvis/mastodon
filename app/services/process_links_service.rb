# frozen_string_literal: true

class ProcessLinksService < BaseService
  include Payloadable

  # Scan status for links to ActivityPub objects and attach them to statuses.
  def call(status)
    return unless status.local?

    @status = status
    @previous_objects = @status.tagged_objects.to_a.dup.compact
    @current_objects = []

    Status.write do |db|
      @db = db
      scan_text!
      assign_tagged_objects!
    end
  end

  private

  def scan_text!
    urls = Extractor.extract_urls_with_indices(@status.text).map { |entity| Addressable::URI.parse(entity[:url]).normalize }

    domains = urls.filter_map(&:host).uniq
    valid_domains = domains.empty? ? [] : StatusGraphQueries::KnownSearchableInstanceDomains.call(@db, domains: domains).map(&:domain)

    urls.each do |url|
      # We only support `FeaturedCollection` at this time.
      object = ActivityPub::TagManager.instance.uri_to_resource(url.to_s, Collection)
      object ||= ResolveURLService.new.call(url.to_s) if valid_domains.include?(url.host)
      next unless object.is_a?(Collection)

      tagged_object = @previous_objects.find { |x| x.object == object || x.uri == url.to_s }
      tagged_object ||= @current_objects.find { |x| x.object == object || x.uri == url.to_s }
      tagged_object ||= build_tagged_object(object, url)

      @current_objects << tagged_object
    end
  end

  def build_tagged_object(object, url)
    @status.build_tagged_object(
      object: object,
      ap_type: 'FeaturedCollection',
      uri: ActivityPub::TagManager.instance.uri_for(object)
    )
  end

  def assign_tagged_objects!
    unless @status.persisted?
      @status.tagged_objects = @current_objects.uniq
      return
    end

    @current_objects.each do |object|
      next if object.persisted?

      object.status_id = @status.id
      object.save!
    end

    removed_objects = @previous_objects - @current_objects
    ids = removed_objects.filter_map(&:id)
    StatusGraphQueries::DeleteTaggedObjectsByIds.call(@db, ids: ids) unless ids.empty?
    @status.preload_tagged_objects(@current_objects.uniq)
  end
end
