# frozen_string_literal: true

require 'rails_helper'
require 'mastodon/cli/cache'

RSpec.describe Mastodon::CLI::Cache do
  subject { cli.invoke(action, arguments, options) }

  let(:cli) { described_class.new }
  let(:arguments) { [] }
  let(:options) { {} }

  it_behaves_like 'CLI Command'

  describe '#clear' do
    let(:action) { :clear }

    before { allow(Rails.cache).to receive(:clear) }

    it 'clears the Rails cache' do
      expect { subject }
        .to output_results('OK')
      expect(Rails.cache).to have_received(:clear)
    end
  end

  describe '#recount' do
    let(:action) { :recount }

    context 'with the `accounts` argument' do
      let(:arguments) { ['accounts'] }
      let(:account_stat) { Fabricate(:account_stat) }

      before do
        account_stat.update(statuses_count: 123)
      end

      it 're-calculates account records in the cache' do
        expect { subject }
          .to output_results('OK')

        expect(account_stat.reload.statuses_count).to be_zero
      end

      it 'counts local visible statuses and follows without changing last post time or remote counters', :aggregate_failures do
        account = account_stat.account
        remote = Fabricate(:account, domain: 'remote.example')
        peer = Fabricate(:account)
        remote_stat = Fabricate(:account_stat, account: remote)
        account.follow!(remote)
        peer.follow!(account)
        Fabricate(:status, account: account)
        Fabricate(:status, account: account, visibility: :direct)
        Fabricate(:status, account: account).discard!
        last_status_at = account_stat.reload.last_status_at
        stub_const('CounterRecount::PAGE_SIZE', 1)

        expect { subject }.to output_results('OK, recounted')
        expect(account_stat.reload).to have_attributes(followers_count: 1, following_count: 1, statuses_count: 1, last_status_at:)
        expect(remote_stat.reload.statuses_count).to eq(123)

        expect(CounterRecount.recount_accounts([account.id])).to eq(0)
      end
    end

    context 'with the `statuses` argument' do
      let(:arguments) { ['statuses'] }
      let(:status_stat) { Fabricate(:status_stat) }

      before do
        StatusFixture.counts(status_stat, replies_count: 123)
      end

      it 're-calculates status records in the cache' do
        expect { subject }
          .to output_results('OK')

        expect(status_stat.reload.replies_count).to be_zero
      end

      it 'counts kept non-direct replies, boosts, favourites and accepted quotes only', :aggregate_failures do
        target = status_stat.status
        Fabricate(:status, thread: target)
        Fabricate(:status, thread: target, visibility: :direct)
        Fabricate(:status, thread: target).discard!
        Fabricate(:status, reblog: target)
        Fabricate(:status, reblog: target).discard!
        Fabricate(:favourite, status: target)
        Fabricate(:quote, quoted_status: target, state: :accepted)
        Fabricate(:quote, quoted_status: target, state: :pending)
        discarded_stat = Fabricate(:status_stat)
        discarded_stat.status.discard!
        StatusFixture.counts(status_stat.reload, replies_count: 99, reblogs_count: 99, favourites_count: 99, quotes_count: 99, untrusted_favourites_count: 50)

        expect { subject }.to output_results('OK, recounted')
        expect(status_stat.reload).to have_attributes(replies_count: 1, reblogs_count: 1, favourites_count: 1, quotes_count: 1, untrusted_favourites_count: 50)
        expect(discarded_stat.reload.replies_count).to eq(123)
      end
    end

    context 'with an unknown type' do
      let(:arguments) { ['other-type'] }

      it 'Exits with an error message' do
        expect { subject }
          .to raise_error(Thor::Error, /Unknown/)
      end
    end
  end
end
