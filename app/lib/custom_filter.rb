# frozen_string_literal: true

# Wire value only, not a model. Stock filters:v3 entries Marshal this exact
# class name using Active Record's 7.1 [database_attributes, new_record] ABI.
# Keep both directions readable while stock and native writers coexist.
class CustomFilter
  extend ActiveModel::Naming

  # AR-free runtime uses the same PG text array wire format without loading
  # Active Record's adapter-specific type registry. Normal Rails/test mode keeps
  # the stock type so existing cache bytes remain identical.
  class PlainContextType
    def initialize
      @encoder = PG::TextEncoder::Array.new.freeze
      @decoder = PG::TextDecoder::Array.new.freeze
    end

    def serialize(value)
      return value unless value.is_a?(Array)

      @encoder.encode(value.map { |item| item.nil? ? nil : item.to_s })
    end

    def deserialize(value)
      values = case value
               when String then @decoder.decode(value)
               when Array then value
               else return value
               end
      values.map { |item| item.nil? ? nil : item.to_s }
    end
  end

  CONTEXT_TYPE = if Mastodon::QsqlRuntime.ar_free?
                   PlainContextType.new
                 else
                   ActiveRecord::Type.lookup(:string, adapter: :postgresql, array: true)
                 end
  TIME_DECODER = PG::TextDecoder::TimestampUtc.new.freeze
  FIELD_NAMES = %w(id account_id action context created_at expires_at phrase updated_at).index_by(&:to_sym).freeze
  TIME_FIELDS = { created_at: :wire_created_at, expires_at: :wire_expires_at, updated_at: :wire_updated_at }.freeze
  private_constant :CONTEXT_TYPE, :TIME_DECODER, :FIELD_NAMES, :TIME_FIELDS

  attr_reader :id, :title, :context, :filter_action

  alias read_attribute_for_serialization public_send

  def initialize(row)
    attributes = row.to_h
    TIME_FIELDS.each { |field, wire_field| attributes[field] = attributes.fetch(wire_field) }
    initialize_attributes(attributes)
  end

  def expired?(now)
    @expires_at && @expires_at < now
  end

  def expires_at
    return @expires_at.dup unless @expires_at.respond_to?(:time_zone)

    # TimeWithZone exposes mutable Time objects through #utc and #time. Keep
    # the wire timestamp private rather than freezing/changing its encoding.
    Time.at(@expires_at.to_r).utc.in_time_zone(@expires_at.time_zone)
  end

  private

  def marshal_dump
    values = { 'id' => id, 'account_id' => @account_id, 'action' => @action, 'context' => CONTEXT_TYPE.serialize(context),
               'created_at' => @created_at, 'expires_at' => @expires_at, 'phrase' => title, 'updated_at' => @updated_at }
    [@field_order.to_h { |name| [name, values.fetch(name)] }, false]
  end

  def marshal_load(payload)
    attributes, new_record = payload
    raise ArgumentError, 'Invalid filters:v3 record' unless payload.is_a?(Array) && payload.size == 2 && attributes.is_a?(Hash) && new_record == false

    initialize_attributes(attributes.symbolize_keys)
  rescue KeyError, TypeError, NoMethodError => e
    raise ArgumentError, 'Invalid filters:v3 record', cause: e
  end

  def initialize_attributes(attributes)
    @field_order = attributes.keys.filter_map { |field| FIELD_NAMES[field] }.freeze
    raise ArgumentError, 'Invalid filters:v3 fields' unless @field_order.size == FIELD_NAMES.size
    @id = attributes.fetch(:id)
    @account_id = attributes.fetch(:account_id)
    @action = attributes.fetch(:action)
    @filter_action = FilterCache::ACTIONS[@action]
    @title = attributes.fetch(:phrase).freeze
    @context = CONTEXT_TYPE.deserialize(attributes.fetch(:context)).map(&:freeze).freeze
    # Use the same PG text decoder as stock Active Record for exact Marshal.
    @created_at, @expires_at, @updated_at = attributes.fetch_values(:created_at, :expires_at, :updated_at).map do |time|
      time = TIME_DECODER.decode(time) if time.is_a?(String)
      time.respond_to?(:in_time_zone) ? time.in_time_zone : time
    end
    freeze
  end
end
