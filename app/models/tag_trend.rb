# frozen_string_literal: true

# == Schema Information
#
# Table name: tag_trends
#
#  id       :bigint(8)        not null, primary key
#  allowed  :boolean          default(FALSE), not null
#  language :string           default(""), not null
#  rank     :integer          default(0), not null
#  score    :float            default(0.0), not null
#  tag_id   :bigint(8)        not null
#
class TagTrend
  include StatusGraph::Record

  I = ActiveModel::Type::Integer.new(limit: 8)
  B = ActiveModel::Type::Boolean.new
  F = ActiveModel::Type::Float.new

  attribute :id, I
  attribute :allowed, B, default: false
  attribute :language, ActiveModel::Type::String.new, default: ''
  attribute :rank, ActiveModel::Type::Integer.new, default: 0
  attribute :score, F, default: 0.0
  attribute :tag_id, I

  def tag
    return @tag if defined?(@tag)

    @tag = tag_id && Tag.find_by(id: tag_id)
  end

  def preload_tag(record)
    @tag = record
    self
  end

  class << self
    def find_one(id)
      cast = cast_id(id)
      row = (read { |db| StatusGraphQueries::FindTagTrend.call(db, id: cast) } if cast)
      return instantiate(row.to_h.stringify_keys) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find TagTrend with 'id'=#{id.inspect}"
    end

    def find_by(attributes)
      attrs = attributes.to_h.symbolize_keys
      if attrs.keys == [:tag_id]
        row = read { |db| StatusGraphQueries::TagTrendByTag.call(db, tag_id: attrs[:tag_id]) }
        return row && instantiate(row.to_h.stringify_keys)
      end
      super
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

  def save(**)
    binds = { allowed: allowed? || false, language: language || '', rank: rank || 0, score: score || 0.0, tag_id: tag_id }
    row = if new_record?
            self.class.write { |db| StatusGraphQueries::InsertTagTrend.call(db, **binds) }
          else
            self.class.write { |db| StatusGraphQueries::UpdateTagTrend.call(db, id: id, **binds) }
          end
    row&.to_h&.each { |key, value| public_send(:"#{key}=", value) if self.class.attribute_names.include?(key.to_s) }
    mark_persisted
    true
  end

  def save!(**)
    raise Mastodon::Persistence::RecordInvalid, self unless save(**)

    true
  end

  def destroy
    self.class.write { |db| StatusGraphQueries::DeleteTagTrend.call(db, id: id) } if persisted?
    mark_destroyed
    self
  end

  def allowed?
    !!self[:allowed]
  end

end
