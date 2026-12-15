# frozen_string_literal: true

# Small shared plumbing for the plain Status graph value records. It is not a
# query builder or an ActiveRecord replacement: every read and write is a
# named statement in a query module, and each model owns its own finders.
module StatusGraph
  module Record
    extend ActiveSupport::Concern

    include ActiveModel::Model
    include ActiveModel::Attributes
    include ActiveModel::Validations::Callbacks

    included do
      extend PlainModelTransaction
    end

    PG_ERRORS = {
      PG::UniqueViolation => Mastodon::Persistence::RecordNotUnique,
      PG::NotNullViolation => Mastodon::Persistence::NotNullViolation,
      PG::ForeignKeyViolation => Mastodon::Persistence::InvalidForeignKey,
      PG::CheckViolation => Mastodon::Persistence::CheckViolation,
      PG::ExclusionViolation => Mastodon::Persistence::ExclusionViolation,
      PG::NumericValueOutOfRange => Mastodon::Persistence::RangeError,
      PG::StringDataRightTruncation => Mastodon::Persistence::ValueTooLong,
      PG::TRSerializationFailure => Mastodon::Persistence::SerializationFailure,
      PG::TRDeadlockDetected => Mastodon::Persistence::Deadlocked,
      PG::QueryCanceled => Mastodon::Persistence::QueryCanceled,
    }.freeze

    ID_TYPE = ActiveModel::Type::Integer.new(limit: 8)
    ID_RANGE = (-(1 << 63)..((1 << 63) - 1))

    class TimeType < ActiveModel::Type::Value
      def cast(value)
        # PG returns Time for columns and ISO strings inside JSON projections.
        # Treat both as UTC so serialization doesn't depend on the process TZ.
        return Time.find_zone!('UTC').parse(value)&.utc if value.is_a?(String)

        value.to_time.getutc if value.respond_to?(:to_time)
      rescue ArgumentError
        nil
      end

      def serialize(value)
        value
      end
    end

    class ArrayType < ActiveModel::Type::Value
      PG_DECODER = PG::TextDecoder::Array.new

      def cast(value)
        return value if value.nil? || value.is_a?(Array)
        return PG_DECODER.decode(value) if value.is_a?(String) && value.start_with?('{')

        value
      rescue ArgumentError
        value
      end
    end

    class JsonType < ActiveModel::Type::Value
      def cast(value)
        return value if value.nil? || value.is_a?(Hash) || value.is_a?(Array)
        return JSON.parse(value) if value.is_a?(String)

        value
      rescue JSON::ParserError
        nil
      end
    end

    class IntegerArrayType < ArrayType
      def cast(value)
        result = super
        result.is_a?(Array) ? result.map { |item| item.nil? ? nil : item.to_i } : result
      end
    end

    class_methods do
      def i18n_scope = :activerecord

      def plain_record? = true

      def model_name
        @model_name ||= ActiveModel::Name.new(self, nil, name)
      end

      def table_name
        @table_name ||= name.demodulize.underscore.pluralize
      end

      Column = Struct.new(:name, :type, :limit, :array, keyword_init: true) do
        def sql_type = type.to_s
      end

      def columns_hash
        @columns_hash ||= attribute_types.each_with_object({}) do |(name, attribute_type), columns|
          array = attribute_type.class.name&.include?('ArrayType') ? true : false
          limit = attribute_type.respond_to?(:limit) ? attribute_type.limit : nil
          columns[name.to_s] = Column.new(name: name.to_s, type: attribute_type.type, limit: limit, array: array)
        end
      end

      def column_names
        attribute_names.map(&:to_s)
      end

      def instantiate(attributes = {})
        record = new(attributes)
        record.send(:mark_persisted)
        record
      end

      def read(&block)
        translate_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
      end

      def write(&block)
        translate_errors do
          Qsql.source.transaction(connection_owner: ApplicationRecord, requires_new: true) do |db, transaction|
            yield(db, transaction)
          end
        end
      end

      def translate_errors
        yield
      rescue PG::Error => e
        target = PG_ERRORS.find { |pg_class, _| e.is_a?(pg_class) }&.last
        raise unless target

        raise target, "#{e.class}: #{e.message}"
      end

      def cast_id(id)
        cast = ID_TYPE.cast(id)
        cast if cast && ID_RANGE.cover?(cast)
      end

      def find(id)
        find_one(id)
      end

      def find_by(attributes)
        attrs = attributes.to_h.symbolize_keys
        raise ArgumentError, "Unsupported #{name} condition: #{attributes.inspect}" unless attrs.keys == [:id]

        cast = cast_id(attrs[:id])
        return unless cast

        find_one(cast)
      rescue Mastodon::Persistence::RecordNotFound
        nil
      end

      def find_by!(attributes)
        find_by(attributes) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find #{name} with #{attributes.inspect}")
      end

      def find_one(id)
        raise Mastodon::Persistence::RecordNotFound, "Couldn't find #{name} with 'id'=#{id.inspect}"
      end

      def find_many(ids)
        Array(ids).filter_map { |id| find_by(id: id) }
      end
    end

    attr_reader :extra_attributes

    def initialize(attributes = nil, **kwargs)
      @new_record = true
      @destroyed = false
      @extra_attributes = {}
      attrs = {}
      (attributes || {}).to_h.each { |key, value| attrs[key.to_s] = value }
      kwargs.each { |key, value| attrs[key.to_s] = value }
      known = {}
      remaining = {}
      attrs.each do |key, value|
        if self.class.attribute_names.include?(key)
          known[key] = value
        else
          remaining[key] = value
        end
      end
      super(known)
      remaining.each do |key, value|
        if respond_to?(:"#{key}=")
          public_send(:"#{key}=", value)
        else
          @extra_attributes[key] = value
        end
      end
      yield self if block_given?
    end

    def reload
      unless persisted? && id
        raise Mastodon::Persistence::RecordNotFound, "Couldn't find #{self.class.name} with 'id'=#{id.inspect}"
      end

      fresh = self.class.find_one(id)
      self.class.attribute_names.each { |name| self[name] = fresh[name] }
      @extra_attributes = fresh.extra_attributes.dup
      @new_record = false
      @destroyed = false
      @saved_snapshot = attributes.deep_dup
      errors.clear
      reset_association_caches_for_reload
      self
    end

    def initialize_dup(other)
      super
      @attributes = @attributes.deep_dup if @attributes.respond_to?(:deep_dup)
      @extra_attributes = @extra_attributes.dup
      self[:id] = nil if self.class.attribute_names.include?('id')
      @new_record = true
      @destroyed = false
      @errors = nil
      @saved_snapshot = nil
      @previous_snapshot = nil
    end

    def persisted? = !@new_record && !@destroyed
    def new_record? = @new_record
    def destroyed? = @destroyed

    def mark_persisted
      @new_record = false
      @saved_snapshot = attributes.deep_dup
      self
    end

    def changed?
      return true if new_record?
      return false unless @saved_snapshot

      attributes != @saved_snapshot
    end

    def changes
      baseline = @saved_snapshot || {}
      attributes.each_with_object({}) do |(name, value), changed|
        changed[name] = [baseline[name], value] unless baseline[name] == value
      end
    end

    def mark_new_record
      @new_record = true
      self
    end

    def mark_destroyed
      @destroyed = true
      self
    end

    def to_param
      id&.to_s
    end

    def to_key
      persisted? ? [id] : nil
    end

    def read_attribute_for_validation(attribute)
      public_send(attribute)
    end

    def read_attribute_for_serialization(attribute)
      public_send(attribute)
    end

    def attributes
      self.class.attribute_names.to_h { |name| [name, self[name]] }
    end

    def [](attribute)
      key = attribute.to_s
      return @attributes.fetch_value(key) if self.class.attribute_names.include?(key)

      @extra_attributes[key]
    end

    def []=(attribute, value)
      key = attribute.to_s
      if self.class.attribute_names.include?(key)
        @attributes.write_from_user(key, value)
      else
        @extra_attributes[key] = value
      end
    end

    def read_attribute(attribute)
      self[attribute]
    end

    def has_attribute?(attribute)
      key = attribute.to_s
      self.class.attribute_names.include?(key) || @extra_attributes.key?(key)
    end

    def attribute_present?(attribute)
      value = self[attribute]
      !value.nil? && !(value.respond_to?(:empty?) && value.empty?)
    end

    def ==(other)
      return true if equal?(other)
      return false unless other.instance_of?(self.class)

      if id.nil?
        false
      else
        other.id == id
      end
    end
    alias eql? ==

    def hash
      id.nil? ? object_id.hash : [self.class, id].hash
    end

    def inspect
      "#<#{self.class.name} #{attributes.compact.map { |k, v| "#{k}: #{v.inspect}" }.join(', ')}>"
    end

    def errors
      @errors ||= ActiveModel::Errors.new(self)
    end

    private

    def reset_association_caches_for_reload; end

    def assign_time(value)
      return value if value.nil? || value.is_a?(Time)
      return value.to_time if value.respond_to?(:to_time)
      return (Time.zone ? Time.zone.parse(value.to_s) : Time.parse(value.to_s)) if value.is_a?(String)

      nil
    rescue ArgumentError
      nil
    end

    # An unsaved association can acquire its ID before the owning draft is
    # saved. Keep that explicitly assigned object until its ID is copied in
    # the write transaction instead of discarding it because the key is nil.
    def matches_foreign_key?(record, key)
      foreign_id = self[key]
      record&.id == foreign_id || (new_record? && foreign_id.nil?)
    end

    def persist_belongs_to_records!(records)
      Array(records).flatten.compact.uniq.each do |record|
        next if record.equal?(self)
        next unless record.respond_to?(:persisted?) && !record.persisted?
        next if record.respond_to?(:destroyed?) && record.destroyed?

        record.save!
      end
    end
    private :persist_belongs_to_records!
  end
end
