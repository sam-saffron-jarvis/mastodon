# frozen_string_literal: true

# == Schema Information
#
# Table name: status_edits
#
#  id                           :bigint(8)        not null, primary key
#  media_descriptions           :text             is an Array
#  ordered_media_attachment_ids :bigint(8)        is an Array
#  poll_options                 :string           is an Array
#  sensitive                    :boolean
#  spoiler_text                 :text             default(""), not null
#  text                         :text             default(""), not null
#  created_at                   :datetime         not null
#  updated_at                   :datetime         not null
#  account_id                   :bigint(8)
#  quote_id                     :bigint(8)
#  status_id                    :bigint(8)        not null
#
class StatusEdit
  include StatusGraph::Record

  class PreservedMediaAttachment < ActiveModelSerializers::Model
    attributes :media_attachment, :description

    delegate :id, :type, :url, :preview_url, :remote_url,
             :preview_remote_url, :text_url, :meta, :blurhash,
             :not_processed?, :needs_redownload?, :local?,
             :file, :thumbnail, :thumbnail_remote_url,
             :shortcode, :video?, :audio?, :discarded?, :on_hold?, to: :media_attachment
  end

  I = ActiveModel::Type::Integer.new(limit: 8)
  T = StatusGraph::Record::TimeType.new
  B = ActiveModel::Type::Boolean.new
  IA = StatusGraph::Record::IntegerArrayType.new
  SA = StatusGraph::Record::ArrayType.new

  attribute :id, I
  attribute :media_descriptions, SA
  attribute :ordered_media_attachment_ids, IA
  attribute :poll_options, SA
  attribute :sensitive, B
  attribute :spoiler_text, ActiveModel::Type::String.new, default: ''
  attribute :text, ActiveModel::Type::String.new, default: ''
  attribute :account_id, I
  attribute :quote_id, I
  attribute :status_id, I
  attribute :created_at, T
  attribute :updated_at, T
  attribute :rate_limit, B, default: true

  def status
    return @status if defined?(@status)

    @status = status_id && Status.find_by(id: status_id)
  end

  def status=(record)
    @status = record
    self.status_id = record&.id
  end

  def preload_status(record)
    @status = record
    self
  end

  def account
    return @account if defined?(@account)

    @account = account_id && Account.find_by(id: account_id)
  end

  def account=(record)
    @account = record
    self.account_id = record&.id
  end

  class << self
    def count
      read { |db| StatusGraphQueries::CountStatusEdits.call(db) }
    end

    def find_one(id)
      cast = cast_id(id)
      row = (read { |db| StatusGraphQueries::FindStatusEdit.call(db, id: cast) } if cast)
      return instantiate(row.to_h.stringify_keys) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find StatusEdit with 'id'=#{id.inspect}"
    end

    def where(attributes = {})
      attrs = attributes.to_h.symbolize_keys
      if attrs.keys == [:status_id]
        return read { |db| StatusGraphQueries::StatusEditsForStatus.call(db, status_id: attrs[:status_id]) }
          .map { |row| instantiate(row.to_h.stringify_keys) }
      end
      raise ArgumentError, "Unsupported StatusEdit condition: #{attributes.inspect}"
    end

    def ordered
      where({})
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

  def local? = status&.local?
  def sensitive? = !!self[:sensitive]
  def rate_limit? = !!self[:rate_limit]
  def application = status&.application
  def edited? = status&.edited?
  def edited_at = status&.edited_at
  def discarded? = status&.discarded?
  def reply? = status&.reply?
  def visibility = status&.visibility
  def language = status&.language

  def quote
    underlying_quote = status&.quote
    return if underlying_quote.nil? || underlying_quote.id != quote_id

    underlying_quote
  end

  def with_preview_card? = false
  def with_media? = ordered_media_attachments.any?
  def with_poll? = poll_options.present?

  def poll
    return @poll if defined?(@poll)
    return @poll = nil if poll_options.blank?

    @poll = Poll.new(options: poll_options, account_id: account_id, status_id: status_id)
  end
  alias preloadable_poll poll

  def emojis
    return @emojis if defined?(@emojis)

    fields = [spoiler_text, text]
    fields += preloadable_poll.options unless preloadable_poll.nil?
    @emojis = CustomEmoji.from_text(fields.join(' '), status.account.domain)
  end

  def ordered_media_attachments
    return @ordered_media_attachments if defined?(@ordered_media_attachments)

    @ordered_media_attachments = begin
      if ordered_media_attachment_ids.nil?
        []
      else
        map = (status&.media_attachments || []).index_by(&:id)
        ordered_media_attachment_ids.map.with_index do |media_attachment_id, index|
          PreservedMediaAttachment.new(media_attachment: map[media_attachment_id], description: media_descriptions[index])
        end
      end
    end.take(Status::MEDIA_ATTACHMENTS_LIMIT)
  end

  def proper = self
  def reblog? = false

  def save(**options)
    validate = options.fetch(:validate, true)
    now = Time.now.utc
    self.created_at ||= now
    self.updated_at = now
    return false if validate && !valid?

    persist_belongs_to_records!([@status, @account])
    self.status_id = @status.id if @status&.id
    self.account_id = @account.id if @account&.id
    binds = {
      media_descriptions: media_descriptions, ordered_media_attachment_ids: ordered_media_attachment_ids,
      poll_options: poll_options, sensitive: sensitive, spoiler_text: spoiler_text || '',
      text: text || '', account_id: account_id, quote_id: quote_id, status_id: status_id,
      created_at: created_at&.getutc&.floor(6), updated_at: updated_at&.getutc&.floor(6),
    }
    row = self.class.write { |db| StatusGraphQueries::InsertStatusEdit.call(db, **binds) }
    row&.to_h&.each { |key, value| public_send(:"#{key}=", value) if self.class.attribute_names.include?(key.to_s) }
    mark_persisted
    true
  rescue PG::Error => e
    translated = StatusGraph::Record::PG_ERRORS.find { |pg_class, _| e.is_a?(pg_class) }&.last
    raise translated, "#{e.class}: #{e.message}" if translated

    raise
  end

  def save!(**)
    raise Mastodon::Persistence::RecordInvalid, self unless save(**)

    true
  end

  def destroy
    self.class.write { |db| StatusGraphQueries::DeleteStatusEdit.call(db, id: id) } if persisted?
    mark_destroyed
    self
  end
end
