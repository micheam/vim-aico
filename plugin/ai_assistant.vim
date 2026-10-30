vim9script
#===============================================================================
#
# Vim plugin for AI Assistant (aico) integration.
#
# This plugin provides commands to interact with the aico CLI tool:
#   :AssistantModel    - Select an AI model interactively
#   :AssistantPersona  - Select a persona interactively
#   :AssistantSession  - Resume a saved session interactively
#   :Assistant [prompt] - Generate text using the current buffer as input
#   :AssistantApply [N] - Apply a proposed edit from the response buffer
#                         to its source buffer
#   :AssistantCompleteEnable / Disable / Toggle
#                       - Inline code completion (ghost text) via `aico serve`
#   :AssistantCompleteProfile - Select a completion profile interactively
#   :AssistantCompleteStatus  - Show the completion daemon connection state
#
# Maintainer:  Michito Maeda <michito.maeda@gmail.com>
# Last Change: 2025-12-06
#
#===============================================================================
import autoload '../autoload/ai_assistant.vim' as ai_assistant

command! -nargs=0 AssistantModel ai_assistant.ShowModelSelector()
command! -nargs=0 AssistantPersona ai_assistant.ShowPersonaSelector()
command! -nargs=0 AssistantSession ai_assistant.ShowSessionSelector()
command! -nargs=* -range Assistant ai_assistant.RunAssistant(<q-args>, <line1>, <line2>, <range>)
command! -nargs=? AssistantApply ai_assistant.ApplyProposal(<q-args>)

# Inline completion (ghost text) via `aico serve`. Off unless
# g:ai_assistant_complete_enable is set; see autoload/ai_assistant_complete.vim.
import autoload '../autoload/ai_assistant_complete.vim' as complete

command! -nargs=0 AssistantCompleteEnable complete.SetEnabled(true)
command! -nargs=0 AssistantCompleteDisable complete.SetEnabled(false)
command! -nargs=0 AssistantCompleteToggle complete.SetEnabled(!complete.Enabled())
command! -nargs=0 AssistantCompleteProfile complete.ShowProfileSelector()
command! -nargs=0 AssistantCompleteStatus echo complete.Status()

augroup ai_assistant_complete
    autocmd!
    autocmd CursorMovedI * complete.OnCursorMovedI()
    autocmd InsertLeavePre,BufLeave,CompleteChanged * complete.Dismiss()
augroup END
