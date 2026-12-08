# frozen_string_literal: true

# Wire value only, not a model. Stock filters:v3 entries Marshal this exact
# class name using Active Record's 7.1 [database_attributes, new_record] ABI.
# Keep both directions readable while stock and native writers coexist.
class CustomFilter
  extend ActiveModel::Naming

  CONTEXT_TYPE = ActiveRecord::Type.lookup(:string, adapter: :postgresql, array: true)
  TIME_DECODER = PG::TextDecoder::TimestampUtc.new.freeze
  private_constant :CONTEXT_TYPE, :TIME_DECODER

  attr_reader :id, :title, :context, :filter_action

  alias read_attribute_for_serialization public_send

  def initialize(row)
    initialize_attributes(row.to_h)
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
    [{ 'id' => id, 'account_id' => @account_id, 'action' => @action, 'context' => CONTEXT_TYPE.serialize(context),
       'created_at' => @created_at, 'expires_at' => @expires_at, 'phrase' => title, 'updated_at' => @updated_at }, false]
  end

  def marshal_load(payload)
    attributes, new_record = payload
    raise ArgumentError, 'Invalid filters:v3 record' unless payload.is_a?(Array) && payload.size == 2 && attributes.is_a?(Hash) && new_record == false

    initialize_attributes(attributes.symbolize_keys)
  end

  def initialize_attributes(attributes)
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
