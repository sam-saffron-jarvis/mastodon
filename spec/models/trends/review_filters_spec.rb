# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Trends review filters' do
  it 'loads the requested status page with its review data in two statements', :aggregate_failures do
    allow(Status).to receive(:default_per_page).and_return(1)
    higher = Fabricate(:status_trend, language: 'en', allowed: true, score: 2)
    lower = Fabricate(:status_trend, language: 'en', allowed: true, score: 1)
    Fabricate(:status_trend, language: 'fr', allowed: true, score: 3)
    Fabricate(:status_trend, language: 'en', allowed: false, score: 4)
    status = lower.status
    mention = Fabricate(:mention, status: status)
    Fabricate(:mention, status: status, silent: true)
    media = Fabricate(:media_attachment, account: status.account, status: status)
    StatusFixture.counts(StatusStat.new(status: status), favourites_count: 2)
    filter = Trends::StatusFilter.new(locale: 'en', trending: 'allowed')

    expect(filter.review_page(1).map(&:id)).to eq([higher.status_id])
    expect(statement_dispatches do
      page = filter.review_page(2)
      expect(page).to have_attributes(total_count: 2, current_page: 2)
      record = page.sole
      expect(record.id).to eq(status.id)
      expect(record.account.id).to eq(status.account_id)
      expect(record.trend.id).to eq(lower.id)
      expect(record.media_attachments.map(&:id)).to eq([media.id])
      expect(record.active_mentions.map(&:id)).to eq([mention.id])
      expect(record.status_stat.favourites_count).to eq(2)
    end).to eq(2)
  end

  it 'counts unreviewed providers directly and does not fetch an out-of-range page', :aggregate_failures do
    allow(PreviewCardProvider).to receive(:default_per_page).and_return(1)
    later = Fabricate(:preview_card_provider, domain: 'z.example.com')
    earlier = Fabricate(:preview_card_provider, domain: 'a.example.com')
    Fabricate(:preview_card_provider, reviewed_at: 1.day.ago)
    filter = Trends::PreviewCardProviderFilter.new(status: :pending_review)

    expect(statement_dispatches { expect(filter.review_count).to eq(2) }).to eq(1)
    expect(filter.review_page(1).map(&:id)).to eq([earlier.id])
    expect(filter.review_page(2).map(&:id)).to eq([later.id])
    expect(statement_dispatches do
      page = filter.review_page(3)
      expect(page).to be_empty
      expect(page.total_count).to eq(2)
    end).to eq(1)
  end
end
