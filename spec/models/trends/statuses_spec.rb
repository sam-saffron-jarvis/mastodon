# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Trends::Statuses do
  subject! { described_class.new(threshold: 5, review_threshold: 10, score_halflife: 8.hours) }

  let!(:at_time) { DateTime.new(2021, 11, 14, 10, 15, 0) }

  describe '#public_page' do
    let!(:today) { at_time }

    let!(:status_foo) { Fabricate(:status, text: 'Foo', language: 'en', trendable: true, created_at: today) }
    let!(:status_bar) { Fabricate(:status, text: 'Bar', language: 'en', trendable: true, created_at: today) }

    before do
      default_threshold_value.times { reblog(status_foo, today) }
      default_threshold_value.times { reblog(status_bar, today) }

      subject.refresh(today)
    end

    context 'with an account' do
      let(:account) { Fabricate(:account) }

      it 'pages the same visible records as a single read' do
        page = subject.public_page(account:, limit: 2)
        expect(page).to contain_exactly(status_foo, status_bar)
        expect(subject.public_page(account:, limit: 1, offset: 1)).to eq([page.last])
      end

      it 'filters out blocked accounts' do
        account.block!(status_foo.account)
        expect(subject.public_page(account:, limit: 10)).to eq [status_bar]
      end

      it 'filters out muted accounts' do
        account.mute!(status_bar.account)
        expect(subject.public_page(account:, limit: 10)).to eq [status_foo]
      end

      it 'filters out blocked-by accounts' do
        status_foo.account.block!(account)
        expect(subject.public_page(account:, limit: 10)).to eq [status_bar]
      end
    end
  end

  context 'with ranked statuses' do
    let!(:higher_score) { Fabricate :status_trend, allowed: true, score: 10, language: 'en' }
    let!(:lower_score) { Fabricate :status_trend, allowed: true, score: 1, language: 'es' }

    it 'returns higher score first' do
      expect(subject.public_page(limit: 10))
        .to eq([higher_score.status, lower_score.status])
    end

    context 'with preferred locale' do
      it 'returns in language order' do
        expect(subject.public_page(limit: 10, locale: 'es'))
          .to eq([lower_score.status, higher_score.status])
      end
    end

    context 'when account has chosen languages' do
      let!(:lang_match_higher_score) { Fabricate :status_trend, allowed: true, score: 10, language: 'is' }
      let!(:lang_match_lower_score) { Fabricate :status_trend, allowed: true, score: 1, language: 'da' }
      let(:user) { Fabricate :user, chosen_languages: %w(da is) }
      let(:account) { Fabricate :account, user: user }

      it 'returns results' do
        expect(subject.public_page(limit: 10, account:, locale: 'en'))
          .to eq([lang_match_higher_score.status, lang_match_lower_score.status, higher_score.status, lower_score.status])
      end
    end
  end

  describe '#add' do
    let(:status) { Fabricate(:status) }

    before do
      subject.add(status, 1, at_time)
    end

    it 'records use' do
      expect(subject.send(:recently_used_ids, at_time)).to eq [status.id]
    end
  end

  it 'includes unapproved rankings only for moderation', :aggregate_failures do
    trend = Fabricate(:status_trend, allowed: false, score: 10)
    expect(subject.moderation_page(limit: 1)).to eq([trend.status])
    expect(subject.public_page(limit: 1)).to be_empty
  end

  describe '#refresh' do
    let!(:today) { at_time }
    let!(:yesterday) { today - 1.day }

    let!(:status_foo) { Fabricate(:status, text: 'Foo', language: 'en', trendable: true, created_at: yesterday) }
    let!(:status_bar) { Fabricate(:status, text: 'Bar', language: 'en', trendable: true, created_at: today, quote: Quote.new(state: :accepted, quoted_status: status_foo)) }
    let!(:status_baz) { Fabricate(:status, text: 'Baz', language: 'en', trendable: true, created_at: today) }
    let!(:untrendable) { Fabricate(:status, text: 'Untrendable', language: 'en', trendable: true, visibility: :unlisted) }
    let!(:untrendable_quote) { Fabricate(:status, text: 'Untrendable quote!', language: 'en', trendable: true, created_at: today, quote: Quote.new(state: :accepted, quoted_status: untrendable)) }

    before do
      default_threshold_value.times { reblog(status_foo, today) }
      default_threshold_value.times { reblog(status_bar, today) }
      default_threshold_value.times { reblog(untrendable, today) }
      default_threshold_value.times { reblog(untrendable_quote, today) }
      (default_threshold_value - 1).times { reblog(status_baz, today) }
    end

    context 'when status trends are refreshed' do
      before do
        subject.refresh(today)
      end

      it 'returns correct statuses from query' do
        results = subject.moderation_page(limit: 10)

        expect(results).to eq [status_bar, status_foo]
        expect(results).to_not include(status_baz, untrendable, untrendable_quote)
      end
    end

    it 'decays scores' do
      subject.refresh(today)
      original_score = status_bar.trend.score
      expect(original_score).to be_a Float
      subject.refresh(today + subject.options[:score_halflife])
      decayed_score = status_bar.trend.reload.score
      expect(decayed_score).to be <= original_score / 2
    end
  end

  def reblog(status, at_time)
    reblog = Fabricate(:status, reblog: status, created_at: at_time)
    subject.add(status, reblog.account_id, at_time)
  end

  def default_threshold_value
    described_class.default_options[:threshold]
  end
end
