# frozen_string_literal: true

# == Schema Information
#
# Table name: preview_card_trends
#
#  id              :bigint(8)        not null, primary key
#  allowed         :boolean          default(FALSE), not null
#  language        :string
#  rank            :integer          default(0), not null
#  score           :float            default(0.0), not null
#  preview_card_id :bigint(8)        not null
#
class PreviewCardTrend
  include StatusGraph::Record

  I = ActiveModel::Type::Integer.new(limit: 8)
  B = ActiveModel::Type::Boolean.new
  F = ActiveModel::Type::Float.new

  attribute :id, I
  attribute :allowed, B, default: false
  attribute :language, ActiveModel::Type::String.new
  attribute :rank, ActiveModel::Type::Integer.new, default: 0
  attribute :score, F, default: 0.0
  attribute :preview_card_id, I

  validates :preview_card, presence: true

  def preview_card
    return @preview_card if defined?(@preview_card) && @preview_card&.id == preview_card_id

    @preview_card = preview_card_id && PreviewCard.find_by(id: preview_card_id)
  end

  def preview_card=(record)
    @preview_card = record
    self.preview_card_id = record&.id
  end

  class << self
    def locales
      read { |db| RankedTrendQueries::LinkLocales.call(db) }.map(&:language)
    end

    def by_rank
      read { |db| RankedTrendQueries::LinkRankOrder.call(db) }.map { |row| instantiate(row.to_h) }
    end

    def ranked_below(rank)
      read { |db| RankedTrendQueries::LinkRankOrder.variant(:cutoff).call(db, rank: rank) }.map { |row| instantiate(row.to_h) }
    end

    def recalculate_ordered_rank
      write { |db| RankedTrendQueries::RecalculateLinkRanks.call(db) }
    end

    def find_by(attributes)
      attrs = attributes.to_h.symbolize_keys
      return super unless attrs.keys == [:preview_card_id]

      row = read { |db| StatusGraphQueries::PreviewCardTrendByCard.call(db, preview_card_id: attrs[:preview_card_id]) }
      row && instantiate(row.to_h.stringify_keys)
    end

    def find_one(id)
      cast = cast_id(id)
      row = (read { |db| StatusGraphQueries::FindPreviewCardTrend.call(db, id: cast) } if cast)
      return instantiate(row.to_h.stringify_keys) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find PreviewCardTrend with 'id'=#{id.inspect}"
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
      persist_belongs_to_records!([@preview_card])
      self.preview_card_id = @preview_card.id if @preview_card
      binds = { allowed: allowed?, language: language, rank: rank, score: score, preview_card_id: preview_card_id }
      if new_record?
        StatusGraphQueries::InsertPreviewCardTrend.call(db, **binds)
      else
        StatusGraphQueries::UpdatePreviewCardTrend.call(db, id: id, **binds)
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

  def update(attributes)
    assign_attributes(attributes)
    save
  end

  def update!(attributes)
    assign_attributes(attributes)
    save!
  end

  def destroy
    self.class.write { |db| StatusGraphQueries::DeletePreviewCardTrend.call(db, id: id) } if persisted?
    mark_destroyed
    self
  end
  alias destroy! destroy

  def allowed?
    !!self[:allowed]
  end

  private

  def reset_association_caches_for_reload
    %i(@preview_card).each do |ivar|
      remove_instance_variable(ivar) if instance_variable_defined?(ivar)
    end
  end
end
