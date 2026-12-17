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
  include ActiveModel::Model
  include ActiveModel::Attributes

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

  validates :status, presence: true
  validate do
    errors.add(:status_id, :invalid) if status && (!status.persisted? || status.id != status_id)
  end

  def self.i18n_scope = :activerecord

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

    if defined?(@status) && @status && @status.account_id == account_id && (author = @status.loaded_author)
      return @account = author
    end

    @account = account_id && Account.find_by(id: account_id)
  end

  def account=(record)
    @account = record
    self.account_id = record&.id
  end

  class << self
    def from_row(attributes)
      attrs = attributes.to_h.transform_keys(&:to_s)
      new(attrs.slice(*attribute_names))
    end
  end

  def persisted? = !id.nil?
  def new_record? = id.nil?
  def destroyed? = false

  def [](attribute)
    @attributes.fetch_value(attribute.to_s)
  end

  def []=(attribute, value)
    @attributes.write_from_user(attribute.to_s, value)
  end

  def ==(other)
    other.is_a?(StatusEdit) && !id.nil? && other.id == id
  end
  alias eql? ==

  def hash
    id.nil? ? object_id.hash : [StatusEdit, id].hash
  end

  def read_attribute_for_serialization(attribute)
    public_send(attribute)
  end

  def local? = status&.local?
  def sensitive? = !!sensitive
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

    attachments = (status&.media_attachments || []).index_by(&:id)
    @ordered_media_attachments = Array(ordered_media_attachment_ids).filter_map.with_index do |attachment_id, index|
      attachment = attachments[attachment_id]
      next unless attachment

      PreservedMediaAttachment.new(media_attachment: attachment, description: media_descriptions&.at(index))
    end.take(Status::MEDIA_ATTACHMENTS_LIMIT)
  end

  def proper = self
  def reblog? = false
end
