# frozen_string_literal: true

# == Schema Information
#
# Table name: featured_tags
#
#  id             :bigint(8)        not null, primary key
#  last_status_at :datetime
#  name           :string
#  statuses_count :bigint(8)        default(0), not null
#  created_at     :datetime         not null
#  updated_at     :datetime         not null
#  account_id     :bigint(8)        not null
#  tag_id         :bigint(8)        not null
#

# A hashtag pinned to a profile.
#
# This is a value record, not an ActiveRecord model: FeaturedTags owns every
# statement against featured_tags. The shape is what the serializers and
# ActivityPub payloads expect: id/name/display_name, account, tag,
# statuses_count, last_status_at and sign?.
class FeaturedTag
  extend ActiveModel::Naming
  extend ActiveModel::Translation
  include ActiveModel::Conversion

  LIMIT = 10

  attr_reader :id, :account_id, :tag_id, :name, :statuses_count, :last_status_at,
              :created_at, :updated_at, :account, :tag

  def self.i18n_scope
    :activerecord
  end

  alias read_attribute_for_validation public_send

  def errors
    @errors ||= ActiveModel::Errors.new(self)
  end

  def initialize(attributes = nil, account: nil, tag: nil, **kwargs)
    attributes = (attributes || {}).to_h.merge(kwargs).symbolize_keys

    @id = attributes[:id]&.to_i
    @account_id = attributes[:account_id]&.to_i
    @tag_id = attributes[:tag_id]&.to_i
    @name = attributes[:name]
    @statuses_count = attributes[:statuses_count].to_i
    @last_status_at = cast_time(attributes[:last_status_at])
    @created_at = cast_time(attributes[:created_at])
    @updated_at = cast_time(attributes[:updated_at])
    @account = account
    @tag = tag
  end

  def display_name
    name || tag.display_name
  end

  def sign?
    true
  end

  def with_associations(account: nil, tag: nil)
    self.class.new(attributes, account: account || self.account, tag: tag || self.tag)
  end

  def attributes
    {
      'id' => id,
      'account_id' => account_id,
      'tag_id' => tag_id,
      'name' => name,
      'statuses_count' => statuses_count,
      'last_status_at' => last_status_at,
      'created_at' => created_at,
      'updated_at' => updated_at,
    }
  end

  def [](attribute)
    attributes[attribute.to_s]
  end

  def ==(other)
    other.instance_of?(self.class) && other.id == id && !id.nil?
  end
  alias eql? ==

  def hash
    [self.class, id].hash
  end

  def inspect
    "#<FeaturedTag id: #{id.inspect}, account_id: #{account_id.inspect}, tag_id: #{tag_id.inspect}, name: #{name.inspect}, statuses_count: #{statuses_count}>"
  end

  private

  def cast_time(value)
    return if value.nil? || value.is_a?(Time)

    Time.zone.parse(value.to_s)
  end
end
