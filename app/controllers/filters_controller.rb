# frozen_string_literal: true

class FiltersController < ApplicationController
  layout 'admin'

  before_action :authenticate_user!
  before_action :set_filter, only: :edit

  def index
    @filters = ::Filters::SettingsIndex.for_account(current_account.id)
  end

  def new
    @filter = ::Filters::Category.new
    @filter.keywords << @filter.build_keyword
  end

  def edit; end

  def create
    @filter = filter_repository.create!(::Filters::Category.new(resource_params))
    redirect_to filters_path
  rescue Mastodon::Persistence::RecordInvalid => e
    @filter = e.record
    render :new
  end

  def update
    @filter = filter_repository.update!(params[:id], resource_params)
    redirect_to filters_path
  rescue Mastodon::Persistence::RecordInvalid => e
    @filter = e.record
    render :edit
  end

  def destroy
    filter_repository.destroy!(params[:id])
    redirect_to filters_path
  end

  private

  def set_filter
    @filter = filter_repository.find(params[:id])
  end

  def filter_repository
    @filter_repository ||= FilterRepository.new(current_account)
  end

  def resource_params
    params.expect(custom_filter: [:title, :expires_in, :filter_action, context: [], keywords_attributes: [[:id, :keyword, :whole_word, :_destroy]]])
  end
end
