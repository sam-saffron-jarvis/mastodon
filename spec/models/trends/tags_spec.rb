# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Trends::Tags do
  subject { described_class.new(threshold: 5, review_threshold: 10) }

  let!(:at_time) { DateTime.new(2021, 11, 14, 10, 15, 0) }

  describe '#add' do
    let(:tag) { Fabricate(:tag) }

    before do
      subject.add(tag, 1, at_time)
    end

    it 'records history' do
      expect(tag.history.get(at_time).accounts).to eq 1
    end

    it 'records use' do
      expect(subject.send(:recently_used_ids, at_time)).to eq [tag.id]
    end
  end

  it 'filters before applying offset and limit; only moderation sees unapproved tags', :aggregate_failures do
    hidden = Fabricate(:tag_trend, allowed: false, score: 30)
    first = Fabricate(:tag_trend, allowed: true, score: 20)
    second = Fabricate(:tag_trend, allowed: true, score: 10)
    expect(subject.moderation_page(limit: 1)).to eq([hidden.tag])
    expect(subject.public_page(limit: 1, offset: -1)).to eq([first.tag])
    expect(subject.public_page(limit: 1, offset: 1)).to eq([second.tag])
  end

  context 'with ranked tags' do
    let!(:higher_score) { Fabricate :tag_trend, allowed: true, score: 10, language: 'en' }
    let!(:lower_score) { Fabricate :tag_trend, allowed: true, score: 1, language: 'es' }

    it 'returns higher score first' do
      expect(subject.public_page(limit: 10))
        .to eq([higher_score.tag, lower_score.tag])
    end

    context 'with preferred locale' do
      it 'returns in language order' do
        expect(subject.public_page(limit: 10, locale: 'es'))
          .to eq([lower_score.tag, higher_score.tag])
      end
    end

    context 'when account has chosen languages' do
      let!(:lang_match_higher_score) { Fabricate :tag_trend, allowed: true, score: 10, language: 'is' }
      let!(:lang_match_lower_score) { Fabricate :tag_trend, allowed: true, score: 1, language: 'da' }
      let(:user) { Fabricate :user, chosen_languages: %w(da is) }
      let(:account) { Fabricate :account, user: user }

      it 'returns results' do
        expect(subject.public_page(limit: 10, account:, locale: 'en'))
          .to eq([lang_match_higher_score.tag, lang_match_lower_score.tag, higher_score.tag, lower_score.tag])
      end
    end
  end

  describe '#refresh' do
    let!(:today) { at_time }
    let!(:yesterday) { today - 1.day }

    let!(:tag_cats) { Fabricate(:tag, name: 'Catstodon', trendable: true) }
    let!(:tag_dogs) { Fabricate(:tag, name: 'DogsOfMastodon', trendable: true) }
    let!(:tag_ocs) { Fabricate(:tag, name: 'OCs', trendable: true) }

    before do
      2.times  { |i| subject.add(tag_cats, i, yesterday) }
      13.times { |i| subject.add(tag_ocs, i, yesterday) }
      16.times { |i| subject.add(tag_cats, i, today) }
      4.times  { |i| subject.add(tag_dogs, i, today) }
    end

    context 'when tag trends are refreshed' do
      before do
        subject.refresh(yesterday + 12.hours)
        subject.refresh(at_time)
      end

      it 'calculates and re-calculates scores, omitting below threshold' do
        expect(subject.moderation_page(limit: 10))
          .to eq([tag_cats, tag_ocs])
          .and not_include(tag_dogs)
      end
    end

    it 'decays scores' do
      subject.refresh(yesterday + 12.hours)
      original_score = TagTrend.find_by(tag: tag_ocs).score
      expect(original_score).to eq 144.0
      subject.refresh(yesterday + 12.hours + subject.options[:max_score_halflife])
      decayed_score = TagTrend.find_by(tag: tag_ocs).score
      expect(decayed_score).to be <= original_score / 2
    end
  end
end
