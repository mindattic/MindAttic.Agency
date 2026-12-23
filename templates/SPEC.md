---
layer: spec
status: living
---
# <Repo> — Product specification

> The complete product, written down before it is built (owner, 2026-11-30, MAT-T360). Every epic, feature and
> story the finished product will have is listed here, built or not. The ticket tree mirrors this file one to one:
> every ID below is a ticket. Nothing gets built unless it is here, and anything taken out of here is closed wont-do
> in the tree. `docs/RELEASE.md` says which part of this the current milestone delivers.

## 1. Product definition
What it is, who it is for, the problem it solves, and the finished product in one paragraph.

## 2. Scope boundary
### 2.1 In the product
The systems the finished product has, one line each.
### 2.2 Never in the product
Ideas that were considered and rejected for good, each with its reason. A request that lands here is closed wont-do,
not filed as proposed.

## 3. Users and roles
Who uses it (the owner, a player, a consuming repo, a scheduled job) and what each one needs from it.

## 4. Requirements
Status is **built** (closed ticket, with evidence) or **MS-n**: the milestone in §7 that delivers it. Every unbuilt
story is approved and prioritised in build order; the planner splits a story into tasks when the queue reaches it.

### E1. <Epic name> — <EPIC-ID> — <built | MS-n>
One line on what this epic delivers.

#### F1.1 <Feature name> — <FEATURE-ID> — <status>
- **S1.1.1 <Story name>** — <STORY-ID> — <status>
  As a <role>, I want <capability>, so that <outcome>.
  Acceptance:
  - Given <state>, when <action>, then <result>.
  Evidence (built only): <commit, file or ticket>.

## 5. Non-functional requirements
Platforms, performance, data and storage, security and secrets, accessibility, offline behaviour.

## 6. Interfaces and dependencies
The MindAttic repos and outside services it uses, the repos that use it, and the contract each side relies on.

## 7. Release sequence
The milestones in build order: the active one (`docs/RELEASE.md`) first, then the planned ones, each naming the epics
it completes and ending with a polish-and-release feature. When the last one is reached, the product is finished.

## 8. Change log
| Date | Change to scope | Ticket |
|---|---|---|
| YYYY-MM-DD | Specification written from README, BIBLE, docs, code and the ticket history | <JOB-ID> |
