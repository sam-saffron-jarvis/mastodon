# frozen_string_literal: true

# == Schema Information
#
# Table name: tag_follows
#
#  id         :bigint(8)        not null, primary key
#  created_at :datetime         not null
#  updated_at :datetime         not null
#  account_id :bigint(8)        not null
#  tag_id     :bigint(8)        not null
#

# A hashtag followed by an account.
#
# This is a value record, not an ActiveRecord model: TagFollows owns every
# statement against tag_follows. The shape is what the endpoints, the fan-out
# and the pagination helpers expect: id, account_id, tag_id, created_at,
# updated_at and the associated Tag (hydrated alongside the page).
class TagFollow
  extend ActiveModel::Naming
  include ActiveModel::Conversion

  attr_reader :id, :account_id, :tag_id, :created_at, :updated_at, :account, :tag

  def initialize(id:, account_id:, tag_id:, created_at:, updated_at:, account: nil, tag: nil)
    @id = id
    @account_id = account_id
    @tag_id = tag_id
    @created_at = created_at
    @updated_at = updated_at
    @account = account
    @tag = tag
  end

  def attributes
    {
      'id' => id,
      'account_id' => account_id,
      'tag_id' => tag_id,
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
    "#<TagFollow id: #{id.inspect}, account_id: #{account_id.inspect}, tag_id: #{tag_id.inspect}>"
  end
end
