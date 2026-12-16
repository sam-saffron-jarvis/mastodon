# frozen_string_literal: true

require 'rails_helper'

RSpec.describe AnnualReport::TopStatuses do
  describe '#generate' do
    subject { described_class.new(account, Time.zone.now.year) }

    context 'with an inactive account' do
      let(:account) { Fabricate :account }

      it 'builds a report for an account' do
        expect(subject.generate)
          .to include(
            top_statuses: include(
              by_reblogs: be_nil,
              by_favourites: be_nil,
              by_replies: be_nil
            )
          )
      end
    end

    context 'with unlisted and non-distributable statuses' do
      let(:account) { Fabricate :account }
      let(:unlisted_status) { Fabricate :status, account: account, visibility: :unlisted }

      before do
        StatusFixture.counts(unlisted_status.status_stat, reblogs_count: -1)
        StatusFixture.counts(Fabricate(:status, account: account).status_stat, reblogs_count: -9)
        StatusFixture.counts(Fabricate(:status, account: account, visibility: :private).status_stat, reblogs_count: 99)
      end

      it 'chooses the distributable status using the stored share count' do
        expect(subject.generate.fetch(:top_statuses))
          .to eq(by_reblogs: unlisted_status.id.to_s, by_favourites: nil, by_replies: nil)
      end
    end

    context 'with discarded posts or posts from other years' do
      let(:account) { Fabricate(:account) }

      it 'does not choose those posts, even with larger share counts' do
        current = Fabricate(:status, account: account)
        StatusFixture.counts(current.status_stat, reblogs_count: 1)
        old = Fabricate(:status, account: account, id: Mastodon::Snowflake.id_at(Time.utc(Time.zone.now.year - 1, 12, 31, 12)))
        discarded = Fabricate(:status, account: account)
        StatusFixture.counts(discarded.status_stat, reblogs_count: 92)
        discarded.discard!
        StatusFixture.counts(old.status_stat, reblogs_count: 90)

        expect(subject.generate.dig(:top_statuses, :by_reblogs)).to eq(current.id.to_s)
      end
    end

    context 'with an active account' do
      let(:account) { Fabricate :account }

      let(:reblogged_status) { Fabricate :status, account: account }
      let(:favourited_status) { Fabricate :status, account: account }
      let(:replied_status) { Fabricate :status, account: account }

      before do
        _other = Fabricate :status
        StatusFixture.counts(reblogged_status.status_stat, reblogs_count: 123)
        StatusFixture.counts(favourited_status.status_stat, favourites_count: 123)
        StatusFixture.counts(replied_status.status_stat, replies_count: 123)
      end

      it 'builds a report for an account' do
        expect(subject.generate)
          .to include(
            top_statuses: include(
              by_reblogs: reblogged_status.id.to_s,
              by_favourites: nil,
              by_replies: nil
            )
          )
      end
    end
  end
end
