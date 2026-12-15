# frozen_string_literal: true

# == Schema Information
#
# Table name: preview_card_providers
#
#  id                  :bigint(8)        not null, primary key
#  domain              :string           default(""), not null
#  icon_content_type   :string
#  icon_file_name      :string
#  icon_file_size      :bigint(8)
#  icon_updated_at     :datetime
#  requested_review_at :datetime
#  reviewed_at         :datetime
#  trendable           :boolean
#  created_at          :datetime         not null
#  updated_at          :datetime         not null
#
class PreviewCardProvider
  include StatusGraph::Record
  include ActiveModel::Validations::Callbacks

  I = ActiveModel::Type::Integer.new(limit: 8)
  T = StatusGraph::Record::TimeType.new
  B = ActiveModel::Type::Boolean.new

  attribute :id, I
  attribute :domain, ActiveModel::Type::String.new, default: ''
  attribute :icon_content_type, ActiveModel::Type::String.new
  attribute :icon_file_name, ActiveModel::Type::String.new
  attribute :icon_file_size, I
  attribute :icon_updated_at, T
  attribute :requested_review_at, T
  attribute :reviewed_at, T
  attribute :trendable, B
  attribute :created_at, T
  attribute :updated_at, T

  before_validation :normalize_domain
  validates :domain, presence: true, domain: true
  validate :validate_unique_domain

  def icon
    @icon ||= StatusGraph::Attachment.new(
      collection: :preview_card_providers, attachment: :icon, record: self,
      filename: icon_file_name, content_type: icon_content_type, local: false
    )
  end

  def requires_review? = reviewed_at.nil?
  def reviewed? = reviewed_at.present?
  def requested_review? = requested_review_at.present?
  def requires_review_notification? = requires_review? && !requested_review?

  def request_review!
    at_time = Time.now.utc.floor(6)
    row = self.class.write { |db| RankedTrendQueries::RequestProviderReview.call(db, id: id, at_time: at_time) }
    return false unless row

    self.requested_review_at = row.requested_review_at
    self.updated_at = row.updated_at
    true
  end

  class << self
    def find_one(id)
      cast = cast_id(id)
      row = (read { |db| StatusGraphQueries::FindPreviewCardProvider.call(db, id: cast) } if cast)
      return instantiate(row.to_h.stringify_keys) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find PreviewCardProvider with 'id'=#{id.inspect}"
    end

    def matching_domain(domain)
      variants = domain_variants(domain)
      return if variants.empty?

      row = read { |db| PreviewCardProviderQueries::MatchingDomain.call(db, domains: variants) }
      row && instantiate(row.to_h.stringify_keys)
    end

    def domain_variants(domain)
      normalized = domain.to_s.downcase
      parts = normalized.split('.')
      (0...parts.length).map { |i| parts[i..].join('.') }
    end

    def find_many(ids)
      ids = Array(ids).filter_map { |id| cast_id(id) }.uniq
      return [] if ids.empty?

      read { |db| PreviewCardProviderQueries::ByIds.call(db, ids:) }.map { |row| instantiate(row.to_h) }
    end

    def reviewed = filtered('reviewed')
    def unreviewed = filtered('unreviewed')
    def trendable = filtered('trendable')
    def not_trendable = filtered('not_trendable')

    def filtered(status)
      Admin::ReadSelection.new do
        read { |db| PreviewCardProviderQueries::Filtered.call(db, status:) }.map { |row| instantiate(row.to_h) }
      end
    end

    def create(attributes = nil, **kwargs, &block)
      record = new(attributes, **kwargs)
      block&.call(record)
      record.save
      record
    end

    def create!(attributes = nil, **kwargs, &block)
      record = new(attributes, **kwargs)
      block&.call(record)
      record.save!
      record
    end
  end

  def save(**options)
    validate = options.fetch(:validate, true)
    now = Time.now.utc
    self.created_at ||= now
    self.updated_at = now
    return false if validate && !valid?

    binds = {
      domain: domain, icon_content_type: icon_content_type, icon_file_name: icon_file_name,
      icon_file_size: icon_file_size, icon_updated_at: icon_updated_at&.getutc&.floor(6),
      requested_review_at: requested_review_at&.getutc&.floor(6),
      reviewed_at: reviewed_at&.getutc&.floor(6), trendable: self[:trendable],
      created_at: created_at&.getutc&.floor(6), updated_at: updated_at&.getutc&.floor(6),
    }
    row = if new_record?
            self.class.write { |db| StatusGraphQueries::InsertPreviewCardProvider.call(db, **binds) }
          else
            self.class.write { |db| StatusGraphQueries::UpdatePreviewCardProvider.call(db, id: id, **binds.except(:created_at)) }
          end
    row&.to_h&.each { |key, value| public_send(:"#{key}=", value) if self.class.attribute_names.include?(key.to_s) }
    mark_persisted
    true
  end

  def save!(**)
    raise Mastodon::Persistence::RecordInvalid, self unless save(**)

    true
  end

  def update(attributes)
    assign_attributes(attributes)
    save
  end

  def review!(trendable)
    row = self.class.write do |db|
      PreviewCardProviderQueries::ReviewOne.call(db, id: id, trendable: trendable, reviewed_at: Time.now.utc.floor(6))
    end
    raise Mastodon::Persistence::RecordNotFound unless row

    assign_attributes(row.to_h)
    mark_persisted
  end

  def destroy
    self.class.write { |db| StatusGraphQueries::DeletePreviewCardProvider.call(db, id: id) } if persisted?
    mark_destroyed
    self
  end

  def trendable?
    !!self[:trendable]
  end

  private

  def normalize_domain
    self.domain = TagManager.instance.normalize_domain(domain)
  rescue Addressable::URI::InvalidURIError, IDN::Idna::IdnaError
    errors.add(:domain, :invalid)
  end

  def validate_unique_domain
    return if domain.blank? || errors.include?(:domain)

    taken = self.class.read { |db| PreviewCardProviderQueries::DomainTaken.call(db, domain: domain, id: id) }
    errors.add(:domain, :taken) if taken
  end
end
