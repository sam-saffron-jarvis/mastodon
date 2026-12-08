# frozen_string_literal: true

require 'rails_helper'

RSpec.describe AccountAliases do
  let(:account) { Fabricate(:account) }
  let(:source) { Fabricate(:account) }
  let(:source_uri) { ActivityPub::TagManager.instance.uri_for(source) }

  it 'normalizes the handle and persists the alias URI on the AR account' do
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

  it 'rolls back the alias and AR account update together' do
    account
    source

    Account.transaction(requires_new: true) do
      described_class::Form.new(account: account, acct: source.acct).save!
      raise ActiveRecord::Rollback
    end

    expect(described_class.for_account(account.id)).to be_empty
    expect(account.reload.also_known_as).to be_empty
  end
end
