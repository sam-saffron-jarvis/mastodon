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

  validates :tag, presence: true

  def tag
    return @tag if defined?(@tag) && @tag&.id == tag_id

    @tag = tag_id && Tag.find_by(id: tag_id)
  end

  def tag=(record)
    @tag = record
    self.tag_id = record&.id
  end

  def preload_tag(record)
    @tag = record
    self
  end

  class << self
    def locales
      read { |db| RankedTrendQueries::TagLocales.call(db) }.map(&:language)
    end

    def by_rank
      read { |db| RankedTrendQueries::TagRankOrder.call(db) }.map { |row| instantiate(row.to_h) }
    end

    def ranked_below(rank)
      read { |db| RankedTrendQueries::TagRankOrder.variant(:cutoff).call(db, rank: rank) }.map { |row| instantiate(row.to_h) }
    end

    def recalculate_ordered_rank
      write { |db| RankedTrendQueries::RecalculateTagRanks.call(db) }
    end

    def find_one(id)
      cast = cast_id(id)
      row = (read { |db| StatusGraphQueries::FindTagTrend.call(db, id: cast) } if cast)
      return instantiate(row.to_h.stringify_keys) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find TagTrend with 'id'=#{id.inspect}"
    end

    def find_by(attributes)
      attrs = attributes.to_h.symbolize_keys
      attrs = { tag_id: attrs[:tag]&.id } if attrs.keys == [:tag]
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

  def save(validate: true)
    return false if validate && !valid?

    row = self.class.write do |db|
      persist_belongs_to_records!([@tag])
      self.tag_id = @tag.id if @tag
      binds = { allowed: allowed?, language: language, rank: rank, score: score, tag_id: tag_id }
      if new_record?
        StatusGraphQueries::InsertTagTrend.call(db, **binds)
      else
        StatusGraphQueries::UpdateTagTrend.call(db, id: id, **binds)
      end
    end
    return false unless row

    assign_attributes(row.to_h)
    mark_persisted
    true
  end

  def save!(**options)
    raise Mastodon::Persistence::RecordInvalid, self unless save(**options)

    true
  end

  def update!(attributes)
    assign_attributes(attributes)
    save!
  end

  def destroy
    self.class.write { |db| StatusGraphQueries::DeleteTagTrend.call(db, id: id) } if persisted?
    mark_destroyed
    self
  end

  def allowed?
    !!self[:allowed]
  end

  private

  def reset_association_caches_for_reload
    %i(@tag).each do |ivar|
      remove_instance_variable(ivar) if instance_variable_defined?(ivar)
    end
  end
end
