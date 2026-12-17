# frozen_string_literal: true

require 'rails_helper'
require 'mastodon/cli/feeds'

RSpec.describe Mastodon::CLI::Feeds do
  subject { cli.invoke(action, arguments, options) }

  let(:cli) { described_class.new }
  let(:arguments) { [] }
  let(:options) { {} }

  it_behaves_like 'CLI Command'

  describe '#build' do
    let(:action) { :build }

    context 'with --all option' do
      let(:options) { { all: true } }

      it 'regenerates feeds only for active confirmed accounts' do
        active = Fabricate(:user)
        second_active = Fabricate(:user)
        dormant = Fabricate(:user, current_sign_in_at: 1.month.ago)
        unconfirmed = Fabricate(:user, confirmed_at: nil)
        suspended = Fabricate(:user, account_attributes: { suspended_at: Time.current })
        deleting = Fabricate(:user, account_attributes: { requested_deletion_at: Time.current })
        stub_const('FeedMaintenance::BATCH_SIZE', 1)
        allow(FeedManager.instance).to receive(:populate_home)

        expect { subject }.to output_results('Regenerated feeds for 2 accounts')
        expect(FeedManager.instance).to have_received(:populate_home).with(active.account).once
        expect(FeedManager.instance).to have_received(:populate_home).with(second_active.account).once
        [dormant, unconfirmed, suspended, deleting].each do |user|
          expect(FeedManager.instance).to_not have_received(:populate_home).with(user.account)
        end
      end
    end

    context 'with a username' do
      before { Fabricate(:account, username: 'alice') }

      let(:arguments) { ['alice'] }

      it 'regenerates feeds for the account' do
        expect { subject }
          .to output_results('OK')
      end
    end

    context 'with invalid username' do
      let(:arguments) { ['invalid-username'] }

      it 'displays an error and exits' do
        expect { subject }
          .to raise_error(Thor::Error, 'No such account')
      end
    end
  end

  describe '#vacuum' do
    let(:action) { :vacuum }

    it 'retains confirmed active home and list feeds while deleting stale keys' do
      active = Fabricate(:user)
      dormant = Fabricate(:user, current_sign_in_at: 1.month.ago)
      unconfirmed = Fabricate(:user, confirmed_at: nil)
      active_list = Fabricate(:list, account: active.account)
      dormant_list = Fabricate(:list, account: dormant.account)
      retained = ["feed:home:#{active.account_id}", "feed:list:#{active_list.id}"]
      stale = ["feed:home:#{dormant.account_id}", "feed:home:#{unconfirmed.account_id}", "feed:list:#{dormant_list.id}", 'feed:home:0', 'feed:list:0']
      keys = retained + stale
      keys.each { |key| redis.zadd(key, 1, 'item') }

      expect { subject }.to output_results('Deleting orphaned home feeds', 'Deleting orphaned list feeds')
      expect(keys.select { |key| redis.exists?(key) }).to match_array(retained)
    ensure
      redis.del(*keys) if keys
    end
  end

  describe '#clear' do
    let(:action) { :clear }

    before do
      allow(redis).to receive(:del).with(key_namespace)
    end

    it 'clears the redis `feed:*` namespace' do
      expect { subject }
        .to output_results('OK')

      expect(redis).to have_received(:del).with(key_namespace).once
    end

    def key_namespace
      redis.keys('feed:*')
    end
  end
end
