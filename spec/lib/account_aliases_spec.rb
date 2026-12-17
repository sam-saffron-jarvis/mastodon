# frozen_string_literal: true

require 'rails_helper'

RSpec.describe AccountAliases do
  let(:account) { Fabricate(:account) }
  let(:source) { Fabricate(:account) }
  let(:source_uri) { ActivityPub::TagManager.instance.uri_for(source) }

  it 'normalizes the handle and persists the alias URI on the account' do
    form = described_class::Form.new(account: account, acct: "  @#{source.acct}  ")

    expect { form.save! }.to change { account.reload.also_known_as }.from([]).to([source_uri])
    expect(described_class.for_account(account.id).sole).to have_attributes(id: form.id, acct: source.acct)
  end

  it 'reports a missing target for both nil and empty URIs' do
    [nil, ''].each do |uri|
      form = described_class::Form.new(account: account, uri: uri)
      expect(form).to_not be_valid
      expect(form.errors[:acct]).to include(I18n.t('migrations.errors.not_found'))
    end
  end

  it 'reports an alias to self' do
    form = described_class::Form.new(account: account, acct: account.acct)

    expect(form).to_not be_valid
    expect(form.errors[:acct]).to include(I18n.t('migrations.errors.move_to_self'))
  end

  it 'reports duplicate URIs per owner, without preventing another owner using the same alias' do
    described_class::Form.new(account: account, acct: source.acct).save!
    duplicate = described_class::Form.new(account: account, acct: source.acct)

    expect { duplicate.save! }.to raise_error(ActiveRecord::RecordInvalid) do |error|
      expect(error.record.errors.of_kind?(:uri, :taken)).to be true
    end
    expect(described_class::Form.new(account: Fabricate(:account), acct: source.acct).save).to be true
  end

  it 'does not permit deleting an alias from another account' do
    form = described_class::Form.new(account: account, acct: source.acct)
    form.save!

    expect { described_class.destroy!(Fabricate(:account), form.id.to_s) }
      .to raise_error(ActiveRecord::RecordNotFound)
    expect { described_class.destroy!(account, form.id.to_s) }
      .to change { account.reload.also_known_as }.from([source_uri]).to([])
  end

  it 'rolls back the alias and account update together' do
    account
    source

    Account.transaction(requires_new: true) do
      described_class::Form.new(account: account, acct: source.acct).save!
      raise ActiveRecord::Rollback
    end

    expect(described_class.for_account(account.id)).to be_empty
    expect(account.reload.also_known_as).to be_empty
  end

  it 'does not rewrite the account when the alias ID was already removed', :aggregate_failures do
    form = described_class::Form.new(account:, acct: source.acct)
    form.save!
    stale_id = form.id
    described_class.destroy!(account, stale_id)
    form = described_class::Form.new(account:, acct: source.acct)
    form.save!
    expect(account).not_to receive(:update)

    expect { described_class.destroy!(account, stale_id) }.to raise_error(Mastodon::Persistence::RecordNotFound)
    expect(described_class.for_account(account.id).sole.id).to eq(form.id)
    expect(account.reload.also_known_as).to eq([source_uri])
  end

  context 'on the standalone writer', :clean_committed_records, use_transactional_tests: false do
    include_context 'with the standalone writer'

    it 'rolls back an alias removal when the account write fails', :aggregate_failures do
      form = described_class::Form.new(account:, acct: source.acct)
      form.save!
      expect(account).to receive(:update).once.and_wrap_original do |update, *args|
        update.call(*args)
        raise Mastodon::Persistence::RecordNotSaved, 'account alias projection failed'
      end

      with_standalone_writer do
        expect { described_class.destroy!(account, form.id) }.to raise_error(Mastodon::Persistence::RecordNotSaved, 'account alias projection failed')
      end

      expect(described_class.for_account(account.id).sole.id).to eq(form.id)
      expect(account.reload.also_known_as).to eq([source_uri])
    end

    it 'scopes form removal and batch purge to the alias owner' do
      owner = account
      other = Fabricate(:account)
      targets = Array.new(3) { Fabricate(:account) }

      with_standalone_writer do
        forms = targets.map { |target| described_class::Form.new(account: owner, acct: target.acct) }
        forms.each(&:save!)
        described_class::Form.new(account: other, acct: targets.last.acct).save!
        events = capture_notifications('sql.qsql') { described_class.destroy!(owner, forms.first.id) }
        expect(events.map { |event| event.payload[:label] }.grep(/\AAccountAliases::Queries::/)).to eq(['AccountAliases::Queries::Delete'])
        expect(described_class.for_account(owner.id).size).to eq(2)
        described_class.purge(owner.id)
      end
      expect(described_class.for_account(owner.id)).to be_empty
      expect(described_class.for_account(other.id).sole.acct).to eq(targets.last.acct)
    end
  end
end
