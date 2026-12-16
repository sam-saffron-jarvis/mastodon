# frozen_string_literal: true

# == Schema Information
#
# Table name: tagged_objects
#
#  id          :bigint(8)        not null, primary key
#  ap_type     :string           not null
#  object_type :string
#  uri         :string
#  created_at  :datetime         not null
#  updated_at  :datetime         not null
#  object_id   :bigint(8)
#  status_id   :bigint(8)        not null
#
# Read-only value record. Posting::TaggedCollections owns every write.
class TaggedObject
  include ActiveModel::Model
  include ActiveModel::Attributes

  I = ActiveModel::Type::Integer.new(limit: 8)
  T = StatusGraph::Record::TimeType.new

  attribute :id, I
  attribute :ap_type, ActiveModel::Type::String.new
  attribute :object_type, ActiveModel::Type::String.new
  attribute :uri, ActiveModel::Type::String.new
  attribute :object_id, I
  attribute :status_id, I
  attribute :created_at, T
  attribute :updated_at, T

  # Existing Active Job payloads contain the model name and primary key.
  def self.find(id)
    row = Status.read { |db| StatusGraphQueries::FindTaggedObject.call(db, id:) }
    raise Mastodon::Persistence::RecordNotFound unless row

    from_row(row)
  end

  def self.from_row(row)
    attrs = row.to_h.stringify_keys
    attrs['object_id'] = attrs.delete('tagged_object_id') if attrs.key?('tagged_object_id')
    new(attrs.slice(*attribute_names))
  end

  def status=(record)
    @status = record
    self.status_id = record&.id
  end

  def object=(record)
    @object = record
    self.object_id = record&.id
    self.object_type = record&.class&.name
  end

  def persisted? = !id.nil?
  def new_record? = id.nil?

  def status
    return @status if defined?(@status)

    @status = status_id && Status.find_by(id: status_id)
  end

  def preload_status(record)
    @status = record
    self
  end

  def object
    return @object if defined?(@object)

    @object = if object_id.nil?
                nil
              elsif object_type == 'Collection'
                Collection.find_by(id: object_id)
              end
  end

  def preload_object(record)
    @object = record
    self
  end

  def ==(other)
    return true if equal?(other)
    return false unless other.instance_of?(self.class)

    !id.nil? && other.id == id
  end
  alias eql? ==

  def hash
    id.nil? ? __id__.hash : [self.class, id].hash
  end
end
