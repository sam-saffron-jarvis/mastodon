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
class TaggedObject
  include StatusGraph::Record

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

  def initialize(attributes = nil, object: nil, status: nil, **kwargs)
    attrs = {}
    (attributes || {}).to_h.each { |key, value| attrs[key.to_s] = value }
    kwargs.each { |key, value| attrs[key.to_s] = value }
    if attrs.key?('object')
      obj = attrs.delete('object')
      attrs['object_id'] ||= obj&.id
      attrs['object_type'] ||= obj&.class&.name
      @object = obj if obj
    end
    status = attrs.delete('status') if attrs.key?('status') && status.nil?
    attrs['status_id'] ||= status&.id if status
    @status = status if status
    @object = object if object
    attrs['object_id'] ||= object&.id if object
    attrs['object_type'] ||= object&.class&.name if object
    super(attrs)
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

  class << self
    def count
      read { |db| StatusGraphQueries::CountTaggedObjects.call(db) }
    end

    def find_one(id)
      cast = cast_id(id)
      row = (read { |db| StatusGraphQueries::FindTaggedObject.call(db, id: cast) } if cast)
      return instantiate(row.to_h.stringify_keys) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find TaggedObject with 'id'=#{id.inspect}"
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

  class << self
    def instantiate(attributes = {})
      attrs = attributes.to_h.transform_keys(&:to_s)
      attrs['object_id'] = attrs.delete('tagged_object_id') if attrs.key?('tagged_object_id')
      super(attrs)
    end
  end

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

  def save(**options)
    validate = options.fetch(:validate, true)
    now = Time.now.utc
    self.created_at ||= now
    self.updated_at = now
    return false if validate && !valid?

    binds = { ap_type: ap_type, object_type: object_type, uri: uri, object_id: object_id || object&.id,
              status_id: status_id, created_at: created_at&.getutc&.floor(6), updated_at: updated_at&.getutc&.floor(6) }
    row = if new_record?
            self.class.write { |db| StatusGraphQueries::InsertTaggedObject.call(db, **binds) }
          else
            self.class.write { |db| StatusGraphQueries::UpdateTaggedObject.call(db, id: id, **binds.except(:created_at)) }
          end
    if row
      attrs = row.to_h.transform_keys(&:to_s)
      attrs['object_id'] = attrs.delete('tagged_object_id') if attrs.key?('tagged_object_id')
      attrs.each { |key, value| public_send(:"#{key}=", value) if self.class.attribute_names.include?(key) }
    end
    mark_persisted
    true
  end

  def save!(**)
    raise Mastodon::Persistence::RecordInvalid, self unless save(**)

    true
  end

  def destroy
    self.class.write { |db| StatusGraphQueries::DeleteTaggedObject.call(db, id: id) } if persisted?
    mark_destroyed
    self
  end
end
