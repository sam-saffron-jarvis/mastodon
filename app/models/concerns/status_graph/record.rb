# frozen_string_literal: true

# Small shared plumbing for the plain Status graph value records. It is not a
# query builder or an ActiveRecord replacement: every read and write is a
# named statement in a query module, and each model owns its own finders.
module StatusGraph
  module Record
    extend ActiveSupport::Concern

    PG_ERRORS = {
      PG::UniqueViolation => ActiveRecord::RecordNotUnique,
      PG::NotNullViolation => ActiveRecord::NotNullViolation,
      PG::ForeignKeyViolation => ActiveRecord::InvalidForeignKey,
      PG::CheckViolation => ActiveRecord::CheckViolation,
      PG::ExclusionViolation => ActiveRecord::ExclusionViolation,
      PG::NumericValueOutOfRange => ActiveRecord::RangeError,
      PG::StringDataRightTruncation => ActiveRecord::ValueTooLong,
      PG::TRSerializationFailure => ActiveRecord::SerializationFailure,
      PG::TRDeadlockDetected => ActiveRecord::Deadlocked,
      PG::QueryCanceled => ActiveRecord::QueryCanceled,
    }.freeze

    ID_TYPE = ActiveModel::Type::Integer.new(limit: 8)
    ID_RANGE = (-(1 << 63)..((1 << 63) - 1))

    class TimeType < ActiveModel::Type::Value
      def cast(value)
        return value if value.nil? || value.is_a?(Time)
        return value.to_time if value.respond_to?(:to_time)

        value.is_a?(String) ? (Time.zone ? Time.zone.parse(value) : Time.parse(value)) : nil
      rescue ArgumentError
        nil
      end

      def serialize(value)
        value
      end
    end

    class ArrayType < ActiveModel::Type::Value
      def cast(value)
        return value if value.nil? || value.is_a?(Array)
        return value.split(',').map(&:to_i) if value.is_a?(String) && value.start_with?('{') && value.end_with?('}')
        return value[1..-2].split(',').map { |v| v.delete('"') } if value.is_a?(String) && value.start_with?('{')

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
        result.is_a?(Array) ? result.map(&:to_i) : result
      end
    end

    included do
      include ActiveModel::Model
      include ActiveModel::Attributes
      include ActiveModel::Validations::Callbacks
    end

    class_methods do
      def i18n_scope = :activerecord

      def model_name
        @model_name ||= ActiveModel::Name.new(self, nil, name)
      end

      def table_name
        @table_name ||= name.demodulize.underscore.pluralize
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
          Qsql.source.transaction(connection_owner: ApplicationRecord, requires_new: true) do |db, _transaction|
            yield(db)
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

        row = read { |db| yield_query(cast, db) }
        row && instantiate(row.to_h.stringify_keys)
      end

      def find_by!(attributes)
        find_by(attributes) || raise(ActiveRecord::RecordNotFound, "Couldn't find #{name} with #{attributes.inspect}")
      end

      def find_one(id)
        cast = cast_id(id)
        row = (read { |db| yield_query(cast, db) } if cast)
        return instantiate(row.to_h.stringify_keys) if row

        raise ActiveRecord::RecordNotFound, "Couldn't find #{name} with 'id'=#{id.inspect}"
      end

      def find_many(ids)
        cast_ids = ids.map { |id| cast_id(id) }
        valid = cast_ids.compact.uniq
        return [] if valid.empty?

        read { |db| yield_query(valid, db) }.map { |row| instantiate(row.to_h.stringify_keys) }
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
      attrs.each do |key, value|
        if self.class.attribute_names.include?(key)
          public_send(:"#{key}=", value)
        else
          @extra_attributes[key] = value
        end
      end
      yield self if block_given?
    end

    def persisted? = !@new_record && !@destroyed
    def new_record? = @new_record
    def destroyed? = @destroyed

    def mark_persisted
      @new_record = false
      self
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

    def attributes
      self.class.attribute_names.to_h { |name| [name, public_send(name)] }
    end

    def [](attribute)
      key = attribute.to_s
      return public_send(key) if self.class.attribute_names.include?(key)

      @extra_attributes[key]
    end

    def []=(attribute, value)
      key = attribute.to_s
      if self.class.attribute_names.include?(key)
        public_send(:"#{key}=", value)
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

    def assign_time(value)
      return value if value.nil? || value.is_a?(Time)
      return value.to_time if value.respond_to?(:to_time)
      return (Time.zone ? Time.zone.parse(value.to_s) : Time.parse(value.to_s)) if value.is_a?(String)

      nil
    rescue ArgumentError
      nil
    end
  end
end
