#include <deque>
#include <cmath>
#include <cstdlib>
#include <atomic>
#include <chrono>
#include <sstream>
#include <mutex>
#include <cstdint>
#include <cstring>
#include <memory>
#include "uevr/Plugin.hpp"
#include <safetyhook.hpp>
#include <windows.h>
#include <intrin.h>
#include "uevr/API.hpp"
using namespace uevr;

static SafetyHookInline g_tickFPMeshTransform_hook{};

static SafetyHookInline g_setWorldTransform_hook{};
static SafetyHookInline g_weaponBoneLoc_hook{};
static SafetyHookInline g_weaponBoneRot_hook{};
static SafetyHookMid g_gaReloadActivate_mid{};
static const uintptr_t TICK_COMPONENT_START = 0x14424d450;
static const uintptr_t TICK_COMPONENT_END = 0x14424d450 + 5000;
static const uintptr_t WRAPPER_START = 0x1433570d0;
static const uintptr_t WRAPPER_END = 0x1433570d0 + 1000;

static bool g_logged_caller = false;
/////////////
// Add these at the top with other includes
#include <vector>
#include <string>
#include <unordered_map>
template<typename T>
struct FRawTArray {
    T* data;
    int32_t count;
    int32_t capacity;
};
struct FGameplayTag {
    uint8_t TagName[0x0C]; // FName
};

struct FGameplayAbilitySpecHandle {
    int32_t Handle;  // was uint32_t, fix this
};

struct FFastArraySerializerItem {
    int32_t ReplicationID;        // 0x0000
    int32_t ReplicationKey;       // 0x0004
    int32_t MostRecentArrayReplicationKey; // 0x0008
};  // 0x000C âœ“

struct FGameplayAbilitySpec : public FFastArraySerializerItem {
    FGameplayAbilitySpecHandle Handle;        // 0x000C
    void* Ability;                            // 0x0010
    int32_t Level;                            // 0x0018
    int32_t InputID;                          // 0x001C
    void* SourceObject;                       // 0x0020
    uint8_t ActiveCount;                      // 0x0028
    uint8_t InputPressed : 1;                 // 0x0029 bit 0
    uint8_t RemoveAfterActivation : 1;
    uint8_t PendingRemove : 1;
    uint8_t bActivateOnce : 1;
    uint8_t Pad_29_hi : 4;
    uint8_t Pad_2A[0x6];                      // 0x002A
    uint8_t Pad_30[0x18];                     // 0x0030 ActivationInfo
    uint8_t Pad_48[0x20];                     // 0x0048 DynamicAbilityTags
    FRawTArray<void*> NonReplicatedInstances; // 0x0068
    FRawTArray<void*> ReplicatedInstances;    // 0x0078
    uint8_t Pad_88[0x8];                      // 0x0088 GameplayEffectHandle
    uint8_t Pad_90[0x60];                     // 0x0090
};

static_assert(sizeof(FGameplayAbilitySpec) == 0xF0);



struct FGameplayTagContainer {
    FRawTArray<FGameplayTag> GameplayTags;
    FRawTArray<FGameplayTag> ParentTags;
};
struct FGameplayAbilitySpecContainer {
    uint8_t Pad[0x108];
    FRawTArray<FGameplayAbilitySpec> Items;
    void* Owner;
};
struct SavedAbilityState {
    int32_t Handle;
    int32_t InputID;
};




struct FAnimLinkableElement {
    uint8_t Pad_0[0x8];
    API::UObject* LinkedMontage;     // 0x08
    int32_t SlotIndex;               // 0x10
    int32_t SegmentIndex;            // 0x14
    uint8_t LinkMethod;              // 0x18
    uint8_t CachedLinkMethod;        // 0x19
    uint8_t Pad_1A[0x2];
    float SegmentBeginTime;          // 0x1C
    float SegmentLength;             // 0x20
    float LinkValue;                 // 0x24
    API::UObject* LinkedSequence;    // 0x28
};

struct FAnimNotifyEvent : public FAnimLinkableElement {
    float DisplayTime;          // 0x0030
    float TriggerTimeOffset;    // 0x0034
    float EndTriggerTimeOffset; // 0x0038
    float TriggerWeightThreshold; // 0x003C
    uint8_t NotifyName[0x0C];   // 0x0040 FName
    uint8_t Pad_4C[0x4];
    API::UObject* Notify;       // 0x0050
    API::UObject* NotifyStateClass; // 0x0058
    float Duration;             // 0x0060
};


struct FCompositeSection : public FAnimLinkableElement {
    uint8_t SectionName[0xC];        // 0x30 FName
    float StartTime;                 // 0x3C
    uint8_t NextSectionName[0xC];    // 0x40 FName
    uint8_t Pad_4C[0x4];
    API::TArray<API::UObject*> MetaData; // 0x50
};
struct FSBZCombinedReloadState {
    uint8_t ReloadState;          // +0x0  ESBZReloadState
    bool bIsEmptyCycleNeeded;     // +0x1
    bool bIsCycleNeeded;          // +0x2
};

static_assert(sizeof(FSBZCombinedReloadState) == 0x3);

struct FSBZReplicatedReloadState {
    FSBZCombinedReloadState Array[3]; // +0x0 -> +0x8
    bool bIsPlaying;                  // +0x9
    bool bIsPlayingEmptyCycleNeeded; // +0xA
};

static_assert(sizeof(FSBZReplicatedReloadState) == 0xB);

static std::unordered_map<std::wstring, SavedAbilityState> g_saved_ability_states{};

static std::vector<std::wstring> g_pending_rerestrict{};



static FGameplayAbilitySpecContainer* get_ability_container() {
    auto pawn = API::get()->get_local_pawn(0);
    if (pawn == nullptr)
        return nullptr;

    auto asc = pawn->get_property_data<API::UObject*>(L"AbilitySystem");
    if (asc == nullptr || *asc == nullptr)
        return nullptr;

    return (*asc)->get_property_data<FGameplayAbilitySpecContainer>(L"ActivatableAbilities");
}

// Re-restrict abilities once they have finished running.
static void rerestrict_tick() {
    if (g_pending_rerestrict.empty()) return;
    auto container = get_ability_container();
    if (!container || !container->Items.data) return;
    auto& items = container->Items;

    for (auto pendingIterator = g_pending_rerestrict.begin(); pendingIterator != g_pending_rerestrict.end();) {
        bool isFinished = true; // spec gone -> drop it
        for (int i = 0; i < items.count; i++) {
            auto& spec = items.data[i];
            if (!spec.Ability) continue;
            if (((API::UObject*)spec.Ability)->get_full_name() != *pendingIterator) continue;

            if (spec.ActiveCount > 0) {
                isFinished = false; // still running, keep the real handle
            }
            else if (g_saved_ability_states.count(*pendingIterator)) {
                spec.Handle.Handle = 0; // ended: restrict again (skipped if Lua unrestricted it meanwhile)
                spec.InputID = -1;
            }
            break;
        }
        if (isFinished) pendingIterator = g_pending_rerestrict.erase(pendingIterator);
        else ++pendingIterator;
    }
}

static void set_abilities_level(const std::vector<std::wstring>& abilityNames, bool disable) {
    auto container = get_ability_container();
    if (container == nullptr)
        return;

    auto& items = container->Items;
    if (items.count == 0 || items.data == nullptr)
        return;

    for (int i = 0; i < items.count; i++) {
        auto& spec = items.data[i];
        if (spec.Ability == nullptr)
            continue;

        auto abilityObj = (API::UObject*)spec.Ability;
        std::wstring fullName = abilityObj->get_full_name();

        for (const auto& abilityName : abilityNames) {
            if (fullName.find(abilityName) == std::wstring::npos)
                continue;

            API::get()->log_info("FOUND SPEC: %ls | Handle=%d | InputID=%d | disable=%d",
                fullName.c_str(), spec.Handle.Handle, spec.InputID, disable);

            if (disable) {
                if (spec.Handle.Handle != 0) {
                    // live handle: always the real one, refresh the save (also replaces stale entries from an old level)
                    int inputIdToSave = spec.InputID;
                    auto savedStateIterator = g_saved_ability_states.find(fullName);
                    if (inputIdToSave == -1 && savedStateIterator != g_saved_ability_states.end()) {
                        inputIdToSave = savedStateIterator->second.InputID; // InputID already blocked by us, keep the real one
                    }
                    g_saved_ability_states[fullName] = { spec.Handle.Handle, inputIdToSave };
                }
                else if (!g_saved_ability_states.count(fullName)) {
                    break; // nothing real to save
                }
                if (spec.ActiveCount > 0) {
                    spec.InputID = -1;                        // block player input right away
                    g_pending_rerestrict.push_back(fullName); // zero the handle once it ends
                }
                else {
                    spec.Handle.Handle = 0;
                    spec.InputID = -1;
                }
            }
            else {
                auto it = g_saved_ability_states.find(fullName);
                if (it != g_saved_ability_states.end()) {
                    spec.Handle.Handle = it->second.Handle;
                    spec.InputID = it->second.InputID;
                    g_saved_ability_states.erase(it);
                }
            }
            break;
        }
    }
}
static void process_tag_container(API::UObject* asc, API::UFunction* removeTagFunc, FGameplayTagContainer* tagContainer, const std::vector<std::wstring>& tagsToRemove) {
    if (!tagContainer || tagContainer->GameplayTags.count == 0) return;
    for (int j = 0; j < tagContainer->GameplayTags.count; j++) {
        auto* fname = (API::FName*)&tagContainer->GameplayTags.data[j];
        auto nameStr = fname->to_string();
        for (const auto& tagName : tagsToRemove) {
            if (nameStr.find(tagName) != std::wstring::npos) {
#pragma pack(push, 1)
                struct FRemoveTagParams {
                    uint8_t GameplayTag[0x0C];
                    int32_t Count;
                };
#pragma pack(pop)
                FRemoveTagParams params{};
                memcpy(params.GameplayTag, &tagContainer->GameplayTags.data[j], 0x0C);
                params.Count = 1;
                asc->process_event(removeTagFunc, &params);
                break;
            }
        }
    }
}
static void remove_tags_from_ability(const std::wstring& abilityName, const std::vector<std::wstring>& tagsToRemove) {
    auto pawn = API::get()->get_local_pawn(0);
    if (!pawn) return;

    auto asc = pawn->get_property_data<API::UObject*>(L"AbilitySystem");
    if (!asc || !*asc) return;

    auto container = get_ability_container();
    if (!container) return;

    auto& items = container->Items;
    if (items.count == 0 || items.data == nullptr) return;

    auto pawnClass = (API::UStruct*)pawn->get_class();
    auto removeTagFunc = pawnClass->find_function(L"RemoveLooseGameplayTag");
    if (!removeTagFunc) {
        API::get()->log_info("RemoveLooseGameplayTag not found");
        return;
    }

    const std::vector<std::wstring> tagLocations = {
        L"BlockAbilitiesWithTag",
        L"CancelAbilitiesWithTag",
        L"ActivationBlockedTags",
        L"ActivationOwnedTags"
    };

    for (int i = 0; i < items.count; i++) {
        auto& spec = items.data[i];
        if (spec.Ability == nullptr) continue;

        auto abilityObj = (API::UObject*)spec.Ability;
        std::wstring fullName = abilityObj->get_full_name();
        if (fullName.find(abilityName) == std::wstring::npos) continue;

        auto processContainer = [&](FGameplayTagContainer* tagContainer) {
            if (!tagContainer || tagContainer->GameplayTags.count == 0) return;
            for (int j = 0; j < tagContainer->GameplayTags.count; j++) {
                auto* fname = (API::FName*)&tagContainer->GameplayTags.data[j];
                auto nameStr = fname->to_string();
                for (const auto& tagName : tagsToRemove) {
                    if (nameStr.find(tagName) != std::wstring::npos) {
#pragma pack(push, 1)
                        struct FRemoveTagParams {
                            uint8_t GameplayTag[0x0C];
                            int32_t Count;
                        };
#pragma pack(pop)
                        FRemoveTagParams params{};
                        memcpy(params.GameplayTag, &tagContainer->GameplayTags.data[j], 0x0C);
                        params.Count = 1;
                        pawn->process_event(removeTagFunc, &params);
                        break;
                    }
                }
            }
            };

        // process CDO
        for (const auto& location : tagLocations) {
            auto tagContainer = abilityObj->get_property_data<FGameplayTagContainer>(location.c_str());
            processContainer(tagContainer);
        }

        // process NRI
        auto& nriArray = spec.NonReplicatedInstances;
        API::get()->log_info("NRI count: %d", nriArray.count);
        for (int j = 0; j < nriArray.count; j++) {
            auto instance = ((API::UObject**)nriArray.data)[j];
            if (!instance) continue;
            for (const auto& location : tagLocations) {
                auto tagContainer = instance->get_property_data<FGameplayTagContainer>(location.c_str());
                processContainer(tagContainer);
            }
        }

        break;
    }
}


static bool reload_reset_is_exec(uintptr_t address)
{
    MEMORY_BASIC_INFORMATION mbi{};

    if (!VirtualQuery((void*)address, &mbi, sizeof(mbi)))
        return false;

    if (mbi.State != MEM_COMMIT || (mbi.Protect & PAGE_GUARD))
        return false;

    DWORD p = mbi.Protect & 0xFF;

    return p == PAGE_EXECUTE ||
        p == PAGE_EXECUTE_READ ||
        p == PAGE_EXECUTE_READWRITE ||
        p == PAGE_EXECUTE_WRITECOPY;
}

static bool reload_reset_has_u32(
    const uint8_t* code,
    size_t size,
    uint32_t value)
{
    if (size < 4)
        return false;

    for (size_t i = 0; i <= size - 4; i++) {
        uint32_t v;
        memcpy(&v, code + i, sizeof(v));

        if (v == value)
            return true;
    }

    return false;
}

static bool reload_reset_has_reload_marker(
    const uint8_t* code,
    size_t size,
    uint32_t reloadStateOffset)
{
    // Array occupies the beginning of FSBZReplicatedReloadState.
    // Look for direct offsets and the compiler's scaled form.
    for (uint32_t delta = 0; delta < 9; delta++) {
        uint32_t offset = reloadStateOffset + delta;

        if (reload_reset_has_u32(code, size, offset))
            return true;

        if ((offset % 3) == 0) {
            if (reload_reset_has_u32(
                code,
                size,
                offset / 3))
            {
                return true;
            }
        }
    }

    return false;
}

static bool reload_reset_has_state_0b(
    const uint8_t* code,
    size_t size)
{
    // mov r8b, 0Bh
    for (size_t i = 0; i + 2 < size; i++) {
        if (code[i] == 0x41 &&
            code[i + 1] == 0xB0 &&
            code[i + 2] == 0x0B)
        {
            return true;
        }
    }

    // Also accept an ordinary imm32 11.
    return reload_reset_has_u32(code, size, 0x0B);
}

static bool reload_reset_has_duplicate_call(
    const uint8_t* code,
    size_t size)
{
    uintptr_t firstTargets[32]{};
    int firstCounts[32]{};
    int targetCount = 0;

    for (size_t i = 0; i + 5 <= size; i++) {
        if (code[i] != 0xE8)
            continue;

        int32_t rel;
        memcpy(&rel, code + i + 1, sizeof(rel));

        uintptr_t target =
            reinterpret_cast<uintptr_t>(code + i + 5) +
            static_cast<int64_t>(rel);

        if (!reload_reset_is_exec(target))
            continue;

        bool found = false;

        for (int j = 0; j < targetCount; j++) {
            if (firstTargets[j] == target) {
                firstCounts[j]++;

                if (firstCounts[j] >= 2)
                    return true;

                found = true;
                break;
            }
        }

        if (!found && targetCount < 32) {
            firstTargets[targetCount] = target;
            firstCounts[targetCount] = 1;
            targetCount++;
        }
    }

    return false;
}

static uintptr_t find_reload_reset_native(API::UObject* pawn)
{
    if (!pawn)
        return 0;

    auto currentIndex =
        pawn->get_property_data<int32_t>(
            L"CurrentEquippableIndex"
        );

    auto reloadState =
        pawn->get_property_data<uint8_t>(
            L"ReplicatedReloadState"
        );

    if (!currentIndex || !reloadState) {
        API::get()->log_error(
            "[RELOAD RESET] properties not found"
        );
        return 0;
    }

    uintptr_t pawnAddress =
        reinterpret_cast<uintptr_t>(pawn);

    uintptr_t indexAddress =
        reinterpret_cast<uintptr_t>(currentIndex);

    uintptr_t reloadAddress =
        reinterpret_cast<uintptr_t>(reloadState);

    if (indexAddress <= pawnAddress ||
        reloadAddress <= pawnAddress)
    {
        return 0;
    }

    uint32_t indexOffset =
        static_cast<uint32_t>(
            indexAddress - pawnAddress
            );

    uint32_t reloadOffset =
        static_cast<uint32_t>(
            reloadAddress - pawnAddress
            );

    auto vtable =
        *reinterpret_cast<uintptr_t**>(pawn);

    if (!vtable)
        return 0;

    MEMORY_BASIC_INFORMATION mbi{};

    if (!VirtualQuery(vtable, &mbi, sizeof(mbi)))
        return 0;

    uintptr_t regionEnd =
        reinterpret_cast<uintptr_t>(
            mbi.BaseAddress
            ) + mbi.RegionSize;

    size_t slots =
        (regionEnd -
            reinterpret_cast<uintptr_t>(vtable)) /
        sizeof(uintptr_t);

    if (slots > 1024)
        slots = 1024;

    uintptr_t found = 0;
    size_t foundSlot = 0;

    for (size_t i = 0; i < slots; i++) {
        uintptr_t fn = vtable[i];

        if (!reload_reset_is_exec(fn))
            continue;

        // Get the ACTUAL function boundaries from the PE unwind table.
        // This prevents accidentally scanning into the next function.
        DWORD64 imageBase = 0;

        PRUNTIME_FUNCTION runtime =
            RtlLookupFunctionEntry(
                static_cast<DWORD64>(fn),
                &imageBase,
                nullptr
            );

        if (!runtime)
            continue;

        uintptr_t start =
            static_cast<uintptr_t>(imageBase) +
            runtime->BeginAddress;

        uintptr_t end =
            static_cast<uintptr_t>(imageBase) +
            runtime->EndAddress;

        if (fn != start || end <= start)
            continue;

        size_t size =
            static_cast<size_t>(end - start);

        if (size < 0x10 || size > 0x400)
            continue;

        auto code =
            reinterpret_cast<const uint8_t*>(start);

        if (!reload_reset_has_u32(
            code,
            size,
            indexOffset))
        {
            continue;
        }

        if (!reload_reset_has_reload_marker(
            code,
            size,
            reloadOffset))
        {
            continue;
        }

        if (!reload_reset_has_state_0b(
            code,
            size))
        {
            continue;
        }

        // FUN_144c2cc38 calls the same SetReloadState
        // helper for 0x0B and again for the wanted state.
        if (!reload_reset_has_duplicate_call(
            code,
            size))
        {
            continue;
        }

        if (found && found != fn) {
            API::get()->log_error(
                "[RELOAD RESET] resolver ambiguous"
            );
            return 0;
        }

        found = fn;
        foundSlot = i;
    }

    if (!found) {
        API::get()->log_error(
            "[RELOAD RESET] function not found"
        );
        return 0;
    }



    return found;
}

////////// Ability Activation
namespace throw_perf {
    using Clock = std::chrono::steady_clock;
    static double ms(Clock::time_point start, Clock::time_point end = Clock::now()) {
        return std::chrono::duration<double, std::milli>(end - start).count();
    }
    struct ActivationTimer {
        bool enabled;
        Clock::time_point start = Clock::now();
        double cancel_ms = 0, activate_ms = 0;
        ~ActivationTimer() {
            if (enabled) API::get()->log_info(
                "[THROW-PERF] activation total=%.3f ms; cancel=%.3f ms; game_activate=%.3f ms",
                ms(start), cancel_ms, activate_ms);
        }
    };
}
static void activate_ability(const std::wstring& abilityName) {
    throw_perf::ActivationTimer timing{ abilityName == L"GA_ThrowItem_C" };
    auto pawn = API::get()->get_local_pawn(0);
    if (pawn == nullptr)
        return;

    auto asc = pawn->get_property_data<API::UObject*>(L"AbilitySystem");
    if (asc == nullptr || *asc == nullptr)
        return;

    auto container = get_ability_container();
    if (container == nullptr)
        return;

    auto& items = container->Items;
    if (items.count == 0 || items.data == nullptr)
        return;

    // 1. Find the target class pointer safely using your working container loop
    API::UObject* targetClass = nullptr;
    for (int i = 0; i < items.count; i++) {
        auto& spec = items.data[i];
        if (spec.Ability == nullptr)
            continue;

        auto abilityObj = (API::UObject*)spec.Ability;
        std::wstring fullName = abilityObj->get_full_name();

        if (fullName.find(abilityName) != std::wstring::npos) {
            // spec.Ability is the CDO instance object. 
            // Calling get_class() on it returns the exact UClass* needed!
            targetClass = (API::UObject*)abilityObj->get_class();
            break;
        }
    }

    if (targetClass == nullptr) {
        API::get()->log_info("activate_ability: ability class not found for: %ls", abilityName.c_str());
        return;
    }

    auto ascClass = (uevr::API::UStruct*)(*asc)->get_class();
    if (ascClass == nullptr)
        return;

    // 2. Look for the Cancel function first to clear out the stuck instance
    auto cancelFunc = ascClass->find_function(L"CancelAbilityClass");
    if (cancelFunc != nullptr) {
        struct FCancelParams {
            API::UObject* AbilityClass;
        } cancelParams{};

        cancelParams.AbilityClass = targetClass;
        const auto cancel_start = throw_perf::Clock::now();
        (*asc)->process_event(cancelFunc, &cancelParams);
        timing.cancel_ms = throw_perf::ms(cancel_start);
        API::get()->log_info("activate_ability: Force cleared existing instances of %ls", abilityName.c_str());
    }

    // 3. Find the activation function
    auto func = ascClass->find_function(L"TryActivateAbilityByClass");
    if (func == nullptr) {
        API::get()->log_info("activate_ability: TryActivateAbilityByClass function not found");
        return;
    }

    // 4. Force strict memory alignment for the engine parameters
#pragma pack(push, 1)
    struct FTryActivateParams {
        API::UObject* InAbilityToActivate; // 0x00
        bool bAllowRemoteActivation;       // 0x08
        bool ReturnValue;                  // 0x09
    };
#pragma pack(pop)

    FTryActivateParams params{};
    params.InAbilityToActivate = targetClass;
    params.bAllowRemoteActivation = true;
    params.ReturnValue = false;

    const auto activation_start = throw_perf::Clock::now();
    (*asc)->process_event(func, &params);
    timing.activate_ms = throw_perf::ms(activation_start);
    API::get()->log_info("activate_ability: %ls result=%d", abilityName.c_str(), params.ReturnValue);
}



static bool end_existing_ability_instance(const std::wstring& abilityName)
{
    auto container = get_ability_container();
    if (!container)
        return false;

    auto& items = container->Items;

    if (!items.data || items.count <= 0)
        return false;

    for (int i = 0; i < items.count; i++) {
        auto& spec = items.data[i];

        if (!spec.Ability || IsBadReadPtr(spec.Ability, 0x100))
            continue;

        auto abilityObj = (API::UObject*)spec.Ability;
        std::wstring fullName = abilityObj->get_full_name();

        if (fullName.find(abilityName) == std::wstring::npos)
            continue;


        // Restore the real spec values temporarily.
        auto savedIt = g_saved_ability_states.find(fullName);
        bool wasDisabled =
            savedIt != g_saved_ability_states.end();

        if (wasDisabled) {
            spec.Handle.Handle = savedIt->second.Handle;
            spec.InputID = savedIt->second.InputID;
        }

        spec.ActiveCount = 0;

        // Snapshot everything before calling EndAbility because
        // EndAbility may modify the arrays.
        std::vector<API::UObject*> targets;

        auto add_unique = [&](API::UObject* obj) {
            if (!obj || IsBadReadPtr(obj, 0x100))
                return;

            for (auto* existing : targets) {
                if (existing == obj)
                    return;
            }

            targets.push_back(obj);
            };

        // -------------------------------------------------
        // 1. THE ABILITY ITSELF
        // -------------------------------------------------
        add_unique(abilityObj);

        // -------------------------------------------------
        // 2. ALL NON-REPLICATED INSTANCES
        // -------------------------------------------------
        if (spec.NonReplicatedInstances.data &&
            spec.NonReplicatedInstances.count > 0)
        {
            auto nri =
                (API::UObject**)spec.NonReplicatedInstances.data;

            for (int j = 0;
                j < spec.NonReplicatedInstances.count;
                j++)
            {
                add_unique(nri[j]);
            }
        }

        // -------------------------------------------------
        // 3. ALL REPLICATED INSTANCES
        // -------------------------------------------------
        if (spec.ReplicatedInstances.data &&
            spec.ReplicatedInstances.count > 0)
        {
            auto ri =
                (API::UObject**)spec.ReplicatedInstances.data;

            for (int j = 0;
                j < spec.ReplicatedInstances.count;
                j++)
            {
                add_unique(ri[j]);
            }
        }


        int endedCount = 0;

        for (size_t j = 0; j < targets.size(); j++) {
            auto* target = targets[j];

            if (!target || IsBadReadPtr(target, 0x100))
                continue;

            auto targetClass =
                (API::UStruct*)target->get_class();

            if (!targetClass)
                continue;

            auto k2End =
                targetClass->find_function(L"K2_EndAbility");

            if (!k2End) {
                API::get()->log_info(
                    "[END] target[%zu] has no K2_EndAbility",
                    j
                );
                continue;
            }



            target->process_event(k2End, nullptr);

            // Keep our spec bookkeeping forced inactive.
            spec.ActiveCount = 0;

            endedCount++;

        }

        spec.ActiveCount = 0;

        // Restore restricted state afterward.
        if (wasDisabled) {
            spec.Handle.Handle = 0;
            spec.InputID = -1;
        }

        API::get()->log_info(
            "[END] Finished %ls | ended=%d Active=%u",
            fullName.c_str(),
            endedCount,
            (unsigned)spec.ActiveCount
        );

        return endedCount > 0;
    }

    return false;
}

static bool g_pawn_ready = false;
static std::chrono::steady_clock::time_point g_last_check{};
static constexpr int CHECK_INTERVAL_MS = 500;

static void UpdatePawnReady() {
    auto now = std::chrono::steady_clock::now();
    auto elapsed = std::chrono::duration_cast<std::chrono::milliseconds>(now - g_last_check).count();
    if (elapsed < CHECK_INTERVAL_MS) return;
    g_last_check = now;

    auto pawn = API::get()->get_local_pawn(0);
    if (pawn == nullptr) {
        g_pawn_ready = false;
        return;
    }

    auto movement = pawn->get_property<API::UObject*>(L"CharacterMovement");
    if (movement == nullptr) {
        g_pawn_ready = false;
        return;
    }

    auto movementMode = movement->get_property<uint8_t>(L"MovementMode");
    g_pawn_ready = movementMode != 0;
}

static bool IsPawnReady() {
    return g_pawn_ready;
}

void __fastcall Hook_TickFPMeshTransform(void* self) {
    if (!IsPawnReady()) {
        g_tickFPMeshTransform_hook.call<void>(self);
        return;
    }
    return;
}

// Does nothing
void __fastcall Hook_SetWeaponBoneLocationOffset(void* self, void* offset) {
    if (!IsPawnReady()) {
        g_weaponBoneLoc_hook.call<void>(self, offset);
        return;
    }
    static float zero[3] = { 0.0f, 0.0f, 0.0f };
    g_weaponBoneLoc_hook.call<void>(self, &zero);
}
// Does nothing
void __fastcall Hook_SetWeaponBoneRotationOffset(void* self, void* offset) {
    if (!IsPawnReady()) {
        g_weaponBoneRot_hook.call<void>(self, offset);
        return;
    }
    static float zero[3] = { 0.0f, 0.0f, 0.0f };
    g_weaponBoneRot_hook.call<void>(self, &zero);
}

void __fastcall Hook_SetWorldLocationAndRotation(void* self, void* translation, void* rotation, uint8_t a, uint64_t b, uint8_t c) {
    if (!IsPawnReady()) {
        g_setWorldTransform_hook.call<void>(self, translation, rotation, a, b, c);
        return;
    }
    g_setWorldTransform_hook.call<void>(self, translation, rotation, a, b, c);
    //  static float zero_rot[3] = { 0.0f, 0.0f, 0.0f };
     // g_setWorldTransform_hook.call<void>(self, translation, zero_rot, a, b, c);
}
static void reset_reload_cycle_native()
{
    auto pawn = API::get()->get_local_pawn(0);

    if (!pawn)
        return;

    static uintptr_t cachedVtable = 0;
    static uintptr_t cachedFunction = 0;

    uintptr_t currentVtable =
        *reinterpret_cast<uintptr_t*>(pawn);

    if (cachedVtable != currentVtable ||
        !cachedFunction)
    {
        cachedFunction =
            find_reload_reset_native(pawn);

        cachedVtable = currentVtable;
    }

    if (!cachedFunction)
        return;

    using ReloadResetFn =
        void(*)(void*, uint8_t);

    reinterpret_cast<ReloadResetFn>(
        cachedFunction
        )(pawn, 0);
}


namespace phone_native {
    using InputFn = void(__fastcall*)(API::UObject*, int32_t);
    struct InputPair { InputFn press = nullptr, release = nullptr; };

    namespace resolver {
        // Match complete native input wrappers. Ignore relocations and extract the
        // virtual slot from the matched instruction instead of fixing its offset.
        static constexpr short press_pattern[] = {
            0x48, 0x83, 0xEC, 0x48, 0x48, 0x8B, 0x01, 0xF2, 0x0F, 0x10, 0x05,  -1,
             -1,  -1,  -1, 0xF2, 0x0F, 0x11, 0x44, 0x24, 0x20, 0x4C, 0x8B, 0x88,
             -1,  -1,  -1,  -1, 0x8B, 0x05,  -1,  -1,  -1,  -1, 0x89, 0x44,
            0x24, 0x28, 0x48, 0x8B, 0x05,  -1,  -1,  -1,  -1, 0x48, 0x89, 0x44,
            0x24, 0x30, 0x48, 0x8B, 0x05,  -1,  -1,  -1,  -1, 0x48, 0x89, 0x44,
            0x24, 0x38, 0x48, 0x85, 0xC0, 0x74, 0x04, 0xF0, 0xFF, 0x40, 0x08, 0x44,
            0x8B, 0xC2, 0x48, 0x8D, 0x54, 0x24, 0x20, 0x41, 0xFF, 0xD1, 0x48, 0x83,
            0xC4, 0x48, 0xC3
        };
        static constexpr short release_pattern[] = {
            0x48, 0x83, 0xEC, 0x48, 0x8B, 0x05,  -1,  -1,  -1,  -1, 0xF2, 0x0F,
            0x10, 0x05,  -1,  -1,  -1,  -1, 0x89, 0x44, 0x24, 0x28, 0x48, 0x8B,
            0x05,  -1,  -1,  -1,  -1, 0x48, 0x89, 0x44, 0x24, 0x30, 0x48, 0x8B,
            0x05,  -1,  -1,  -1,  -1, 0xF2, 0x0F, 0x11, 0x44, 0x24, 0x20, 0x48,
            0x89, 0x44, 0x24, 0x38, 0x48, 0x85, 0xC0, 0x74, 0x04, 0xF0, 0xFF, 0x40,
            0x08, 0x44, 0x8B, 0xC2, 0x48, 0x8D, 0x54, 0x24, 0x20, 0xE8,  -1,  -1,
             -1,  -1, 0x48, 0x83, 0xC4, 0x48, 0xC3
        };
        template<class T> bool read(uintptr_t address, T& value) {
            SIZE_T count = 0;
            return ReadProcessMemory(GetCurrentProcess(), reinterpret_cast<void*>(address),
                &value, sizeof(value), &count) && count == sizeof(value);
        }
        template<size_t N> bool match(const unsigned char(&code)[N], const short(&pattern)[N]) {
            for (size_t i = 0; i < N; ++i)
                if (pattern[i] >= 0 && code[i] != pattern[i]) return false;
            return true;
        }
        bool executable(uintptr_t address) {
            MEMORY_BASIC_INFORMATION memory{};
            if (!VirtualQuery(reinterpret_cast<void*>(address), &memory, sizeof(memory)) ||
                memory.State != MEM_COMMIT || (memory.Protect & PAGE_GUARD)) return false;
            const auto protection = memory.Protect & 0xFF;
            if (protection != PAGE_EXECUTE && protection != PAGE_EXECUTE_READ &&
                protection != PAGE_EXECUTE_READWRITE && protection != PAGE_EXECUTE_WRITECOPY) return false;
            return true;
        }
        bool function(uintptr_t address, size_t exact_size = 0) {
            if (!executable(address)) return false;
            DWORD64 image = 0;
            auto entry = RtlLookupFunctionEntry(address, &image, nullptr);
            return entry && image == reinterpret_cast<uintptr_t>(GetModuleHandleW(nullptr)) &&
                image + entry->BeginAddress == address &&
                (!exact_size || entry->EndAddress - entry->BeginAddress == exact_size);
        }
        template<size_t N> uintptr_t relative(uintptr_t start, const unsigned char(&code)[N], size_t displacement) {
            int32_t offset = 0;
            std::memcpy(&offset, code + displacement, sizeof(offset));
            return start + displacement + sizeof(offset) + static_cast<intptr_t>(offset);
        }
        bool pair(uintptr_t vtable, uintptr_t press, uintptr_t release) {
            unsigned char p[sizeof(press_pattern) / sizeof(short)]{};
            unsigned char r[sizeof(release_pattern) / sizeof(short)]{};
            if (!function(press, sizeof(p)) || !function(release, sizeof(r)) ||
                !read(press, p) || !read(release, r) ||
                !match(p, press_pattern) || !match(r, release_pattern)) return false;

            // Both wrappers must construct the same engine-owned FKey. These offsets
            // describe instructions in the complete patterns above, not object layouts.
            const auto key = relative(press, p, 11);
            if (relative(press, p, 30) != key + 8 ||
                relative(press, p, 41) != key + 16 || relative(press, p, 53) != key + 24 ||
                relative(release, r, 14) != key || relative(release, r, 6) != key + 8 ||
                relative(release, r, 25) != key + 16 || relative(release, r, 37) != key + 24)
                return false;
            unsigned char key_bytes[32]{};
            if (!read(key, key_bytes)) return false;

            int32_t slot = 0;
            std::memcpy(&slot, p + 24, sizeof(slot));
            uintptr_t dispatcher = 0;
            return slot >= 0 && slot < 512 * sizeof(uintptr_t) && slot % sizeof(uintptr_t) == 0 &&
                read(vtable + slot, dispatcher) && function(dispatcher) &&
                function(relative(release, r, 70));
        }
        InputPair find(uintptr_t vtable) {
            InputPair result{};
            // Bounded read-only search. Nothing is called while resolving.
            for (size_t i = 0; i + 1 < 512; ++i) {
                uintptr_t entries[2]{};
                if (!read(vtable + i * sizeof(uintptr_t), entries) ||
                    !executable(entries[0]) || !executable(entries[1])) break;
                if (!pair(vtable, entries[0], entries[1])) continue;
                auto press = reinterpret_cast<InputFn>(entries[0]);
                auto release = reinterpret_cast<InputFn>(entries[1]);
                if (result.press && (result.press != press || result.release != release)) {
                    API::get()->log_error("[PHONE-NATIVE] Ambiguous input wrappers; tap ignored.");
                    return {};
                }
                result = { press, release };
            }
            if (!result.press)
                API::get()->log_error("[PHONE-NATIVE] Input wrappers not recognized; tap ignored.");
            return result;
        }
    } // namespace resolver

    struct InputChannel {
        const int32_t input_id;
        const char* label;
        InputChannel(int32_t id, const char* name) : input_id(id), label(name) {}
        enum class Action { Tap, Hold, Press, Release };
        struct Command { Action action; float seconds; };
        std::mutex command_mutex;
        std::deque<Command> commands;
        uintptr_t cached_vtable = 0;
        InputPair input{};
        API::UObject* held_asc = nullptr;
        float remaining = 0.0f;
        static constexpr float max_hold_seconds = 10.0f;

        static API::UObject* local_asc() {
            auto pawn = API::get()->get_local_pawn(0);
            if (!pawn) return nullptr;
            auto asc = pawn->get_property_data<API::UObject*>(L"AbilitySystem");
            return asc ? *asc : nullptr;
        }
        void request(const char* data) {
            const std::string mode = data ? data : "";
            if (input_id == 14 && !mode.empty() && mode != "tap" && mode != "press" && mode != "release") {
                return;
            }
            Command command{ Action::Tap, 0.0f };
            if (mode.empty() || mode == "tool" || mode == "tap") {
                command = { Action::Tap, 0.0f };
            }
            else if (mode == "gadget" || mode == "hold") {
                command = { Action::Hold, 2.0f };
            }
            else if (mode == "press") {
                command = { Action::Press, max_hold_seconds };
            }
            else if (mode == "release") {
                command = { Action::Release, 0.0f };
            }
            else if (mode.compare(0, 7, "gadget:") == 0) {
                // Optional duration in milliseconds, e.g. gadget:2500.
                const auto digits = mode.substr(7);
                if (digits.empty() || digits.size() > 5 || digits.find_first_not_of("0123456789") != std::string::npos) {
                    return;
                }
                const auto milliseconds = std::strtoul(digits.c_str(), nullptr, 10);
                if (milliseconds == 0 || milliseconds > 10000) {
                    return;
                }
                command = { Action::Hold, static_cast<float>(milliseconds) / 1000.0f };
            }
            else {
                return;
            }
            std::lock_guard<std::mutex> lock(command_mutex);
            // Preserve down/up order, including when both arrive before the next tick.
            if (!commands.empty() && commands.back().action == command.action) return;
            if (commands.size() >= 32) {
                commands.clear();
                commands.push_back({ Action::Release, 0.0f });
                API::get()->log_error("[PHONE-NATIVE] Input queue overflow; release queued.");
                return;
            }
            commands.push_back(command);
        }
        void end_hold() {
            auto asc = local_asc();
            auto previous = held_asc;
            held_asc = nullptr;
            uintptr_t vtable = 0;
            if (asc != previous || !asc ||
                !resolver::read(reinterpret_cast<uintptr_t>(asc), vtable) || vtable != cached_vtable) {
                API::get()->log_error("[PHONE-NATIVE] ASC changed during hold; old object not called.");
                return;
            }
            input.release(asc, input_id);
        }
        void tick(float delta) {
            // One queued command per game tick keeps a same-frame press/release ordered.
            Command command{ Action::Release, 0.0f };
            bool have_command = false;
            {
                std::lock_guard<std::mutex> lock(command_mutex);
                if (!commands.empty()) {
                    command = commands.front();
                    commands.pop_front();
                    have_command = true;
                }
            }
            if (held_asc) {
                const auto current = local_asc();
                if (current != held_asc) {
                    end_hold();
                    std::lock_guard<std::mutex> lock(command_mutex);
                    commands.clear();
                    return;
                }
                if (std::isfinite(delta) && delta > 0.0f) remaining -= delta;
                if (remaining <= 0.0f || (have_command && command.action == Action::Release))
                    end_hold();
                // Repeated presses never extend the hold; do not start overlapping taps.
                return;
            }
            if (!have_command || command.action == Action::Release) return;
            auto asc = local_asc();
            uintptr_t vtable = 0;
            if (!asc || !resolver::read(reinterpret_cast<uintptr_t>(asc), vtable) || !vtable) {
                API::get()->log_info("[PHONE-NATIVE] No local ASC; tap ignored.");
                return;
            }
            if (vtable != cached_vtable) {
                input = resolver::find(vtable);
                cached_vtable = vtable;
            }
            if (!input.press) return;
            // Revalidate the live pair before each new press, not while releasing.
            if (!resolver::pair(vtable, reinterpret_cast<uintptr_t>(input.press),
                reinterpret_cast<uintptr_t>(input.release))) {
                API::get()->log_error("[PHONE-NATIVE] Input wrappers changed; command ignored.");
                input = {};
                return;
            }
            held_asc = asc;
            remaining = command.seconds;
            input.press(asc, input_id);
            API::get()->log_info("[INPUT-NATIVE] PRESS %s/%d mode=%s maximum=%.3fs", label, input_id,
                command.action == Action::Tap ? "tap" : command.action == Action::Hold ? "gadget-hold" : "manual",
                remaining);
        }
    }; // InputChannel: independent queues and held state for each logical input.
    static InputChannel tool{ 27, "ToolEquip" };
    static InputChannel throwable{ 14, "ThrowItem" };
    static void request(const char* data) { tool.request(data); }
    static void request_throwable(const char* data) { throwable.request(data); }
    static void tick(float delta) {
        tool.tick(delta);
        throwable.tick(delta);
    }
} // namespace phone_native

// Direct release of an already-active GA_ThrowItem instance.
// Resolve by code shape; do not call the CDO or force throwable state/RPCs.
namespace throw_direction_native {
    struct Vector { double x{}, y{}, z{}; };
    static bool finite(const Vector& v) {
        return std::isfinite(v.x) && std::isfinite(v.y) && std::isfinite(v.z);
    }
    static bool parse(const char* text, Vector& v) {
        std::istringstream stream(text);
        char first{}, second{};
        if (!(stream >> v.x >> first >> v.y >> second >> v.z) ||
            first != ',' || second != ',' || !finite(v)) return false;
        stream >> std::ws;
        if (!stream.eof()) return false;
        const double length = std::hypot(std::hypot(v.x, v.y), v.z);
        if (!std::isfinite(length) || length < 1e-8) return false;
        v.x /= length; v.y /= length; v.z /= length;
        return true;
    }

    // Match the native construction of direction + spawn position, before either local
    // launch or target-data replication. No executable RVA or vtable slot is fixed.
    // Stack locations and object layout are supported only for this validated shape.
    static constexpr short launch_pattern[] = {
        0x48,0x8B,0x8E,0xD0,0x04,0x00,0x00,0x48,0x8D,0x55,0x97,
        0x4C,0x8B,0xC0,0x48,0x8B,0xD8,0x4C,0x8B,0x09,
        0x41,0xFF,0x91,0x40,0x0E,0x00,0x00,
        0xF3,0x0F,0x10,0x93,0xD4,0x01,0x00,0x00,
        0x48,0x8D,0x55,0xAF,0x48,0x8B,0x8E,0xD0,0x04,0x00,0x00,
        0xE8,-1,-1,-1,-1,
        0x48,0x8B,0x8E,0xD0,0x04,0x00,0x00,0xE8,-1,-1,-1,-1,
        0x48,0x8B,0x8E,0xD8,0x04,0x00,0x00,0x4C,0x8D,0x45,0xAF,
        0x4C,0x8B,0x9E,0xD0,0x04,0x00,0x00,0x48,0x8D,0x55,0x97,
        0x44,0x8B,0xC8,0xC6,0x44,0x24,0x20,0x00,0x4C,0x8B,0x21,
        0x49,0x8B,0x0B,0x4C,0x8B,0x91,0x30,0x0E,0x00,0x00,
        0x49,0x8B,0xCB,0x41,0xFF,0xD2
    };
    static constexpr short thunk_pattern[] = {
        0x41,0xB0,0x01,0x33,0xD2,0xE9,-1,-1,-1,-1
    };
    static SafetyHookMid hook{};
    static uintptr_t hooked_vtable{};
    static std::mutex state_mutex;
    struct Armed {
        uintptr_t ability{};
        Vector direction{};
        DWORD thread{};
        ULONGLONG deadline{};
    };
    static Armed armed{};

    static void clear() {
        std::lock_guard<std::mutex> lock(state_mutex);
        armed = {};
    }
    static void expire() {
        bool expired = false;
        {
            std::lock_guard<std::mutex> lock(state_mutex);
            if (armed.ability && GetTickCount64() >= armed.deadline) {
                armed = {};
                expired = true;
            }
        }
        if (expired) API::get()->log_error("[THROW-DIRECTION] Timed out before launch; override cleared.");
    }
    static void at_launch(SafetyHookContext& ctx) {
        Vector direction{};
        {
            std::lock_guard<std::mutex> lock(state_mutex);
            if (!armed.ability || armed.ability != ctx.rsi ||
                armed.thread != GetCurrentThreadId()) return;
            if (GetTickCount64() >= armed.deadline) { armed = {}; return; }
            direction = armed.direction;
            armed = {}; // Apply once, only to the armed local throw ability.
        }
        Vector native_direction{}, spawn_position{};
        if (ctx.rbp < 0x69 ||
            !phone_native::resolver::read(ctx.rbp - 0x69, native_direction) ||
            !phone_native::resolver::read(ctx.rbp - 0x51, spawn_position) ||
            !finite(native_direction) || !finite(spawn_position) || !finite(direction)) {
            API::get()->log_error("[THROW-DIRECTION] Invalid launch vectors; native aim retained.");
            return;
        }
        // The FIRST vector is direction, the SECOND is spawn position.
        // Native launch copies the first vector to its direction argument and
        // computes ProjectileMovementComponent.Velocity = direction * InitialSpeed.
        // Target-data replication likewise stores direction first, position second.
        // Do not change spawn position or scale direction by distance/world position.
        SIZE_T written{};
        if (!WriteProcessMemory(GetCurrentProcess(), reinterpret_cast<void*>(ctx.rbp - 0x69),
            &direction, sizeof(direction), &written) || written != sizeof(direction)) {
            API::get()->log_error("[THROW-DIRECTION] Could not replace launch direction.");
            return;
        }
    }

    static uintptr_t locate(uintptr_t vtable) {
        using namespace phone_native::resolver;
        uintptr_t found{};
        for (size_t slot = 0; slot < 512; ++slot) {
            uintptr_t address{};
            if (!read(vtable + slot * sizeof(uintptr_t), address) || !executable(address)) break;
            unsigned char thunk[sizeof(thunk_pattern) / sizeof(short)]{};
            if (!read(address, thunk) || !match(thunk, thunk_pattern)) continue;
            const auto body = relative(address, thunk, 6);
            if (!function(body)) continue;
            DWORD64 image{};
            auto entry = RtlLookupFunctionEntry(body, &image, nullptr);
            if (!entry) continue;
            const size_t length = entry->EndAddress - entry->BeginAddress;
            if (length < sizeof(launch_pattern) / sizeof(short) || length > 0x4000) continue;
            std::vector<unsigned char> bytes(length);
            SIZE_T got{};
            if (!ReadProcessMemory(GetCurrentProcess(), reinterpret_cast<void*>(body),
                bytes.data(), bytes.size(), &got) || got != bytes.size()) continue;
            for (size_t i = 0; i + sizeof(launch_pattern) / sizeof(short) <= length; ++i) {
                unsigned char window[sizeof(launch_pattern) / sizeof(short)]{};
                std::memcpy(window, bytes.data() + i, sizeof(window));
                if (!match(window, launch_pattern) ||
                    !function(relative(body + i, window, 0x2F))) continue;
                // The second helper is a leaf getter without an unwind entry.
                const auto getter = relative(body + i, window, 0x3B);
                unsigned char getter_code[7]{};
                static constexpr short getter_pattern[] = { 0x8B,0x81,0x14,0x12,0x00,0x00,0xC3 };
                if (!executable(getter) || !read(getter, getter_code) ||
                    !match(getter_code, getter_pattern)) continue;
                const auto site = body + i + 0x33;
                if (found && found != site) return 0;
                found = site;
            }
        }
        return found;
    }
    static bool arm(API::UObject* ability, const Vector& direction) {
        clear();
        const auto object = reinterpret_cast<uintptr_t>(ability);
        // Reflected properties must agree with the object accesses in the pattern.
        if (reinterpret_cast<uintptr_t>(ability->get_property_data<API::UObject*>(L"OwnerCharacter")) != object + 0x4D0 ||
            reinterpret_cast<uintptr_t>(ability->get_property_data<FRawTArray<API::UObject*>>(L"ThrowableArray")) != object + 0x4D8)
            return false;
        uintptr_t vtable{};
        if (!phone_native::resolver::read(object, vtable)) return false;
        if (hook.target()) {
            if (hooked_vtable != vtable) return false;
        }
        else {
            const auto site = locate(vtable);
            if (!site) return false;
            // Do not hold state_mutex while SafetyHook suspends other threads.
            hook = safetyhook::create_mid(reinterpret_cast<void*>(site), at_launch);
            if (!hook.target()) return false;
            hooked_vtable = vtable;
        }
        std::lock_guard<std::mutex> lock(state_mutex);
        armed = { object, direction, GetCurrentThreadId(), GetTickCount64() + 5000 };
        return true;
    }
} // namespace throw_direction_native

namespace throw_release_native {
    static std::mutex request_mutex;
    static bool pending = false;
    static bool pending_directed = false;
    static throw_direction_native::Vector pending_direction{};
    using ReleaseFn = void(__fastcall*)(API::UObject*);
    static constexpr short release_pattern[] = {
        0x48, 0x83, 0xEC, 0x28, 0x80, 0xB9, 0xF8, 0x04, 0x00, 0x00,
        0x00, 0x75, 0x16, 0x48, 0x83, 0xB9, 0xF0, 0x04, 0x00, 0x00,
        0x00, 0xC6, 0x81, 0xF8, 0x04, 0x00, 0x00, 0x01, 0x75, 0x05,
        0xE8, -1, -1, -1, -1, 0x48, 0x83, 0xC4, 0x28, 0xC3
    };

    static ReleaseFn resolve(API::UObject* ability) {
        uintptr_t vtable = 0;
        if (!phone_native::resolver::read(reinterpret_cast<uintptr_t>(ability), vtable)) return nullptr;
        // Game-thread-only cache. Store code identity, never an ability instance.
        static uintptr_t cached_vtable = 0;
        static ReleaseFn cached_release = nullptr;
        if (cached_release && cached_vtable == vtable) {
            unsigned char code[sizeof(release_pattern) / sizeof(short)]{};
            const auto address = reinterpret_cast<uintptr_t>(cached_release);
            if (phone_native::resolver::read(address, code) &&
                phone_native::resolver::match(code, release_pattern) &&
                phone_native::resolver::function(
                    phone_native::resolver::relative(address, code, 31)))
                return cached_release;
            cached_release = nullptr;
            cached_vtable = 0;
        }
        uintptr_t found = 0;
        for (size_t i = 0; i < 512; ++i) {
            uintptr_t address = 0;
            if (!phone_native::resolver::read(vtable + i * sizeof(uintptr_t), address) ||
                !phone_native::resolver::executable(address)) break;
            unsigned char code[sizeof(release_pattern) / sizeof(short)]{};
            if (!phone_native::resolver::function(address, sizeof(code)) ||
                !phone_native::resolver::read(address, code) ||
                !phone_native::resolver::match(code, release_pattern)) continue;
            // The matched E8 must lead to a real native function in the game image.
            if (!phone_native::resolver::function(
                phone_native::resolver::relative(address, code, 31))) continue;
            if (found && found != address) return nullptr;
            found = address;
        }
        if (found) {
            cached_vtable = vtable;
            cached_release = reinterpret_cast<ReleaseFn>(found);
        }
        return reinterpret_cast<ReleaseFn>(found);
    }
    static API::UObject* active_instance() {
        auto pawn = API::get()->get_local_pawn(0);
        auto container = get_ability_container();
        if (!pawn || !container) return nullptr;
        FRawTArray<FGameplayAbilitySpec> specs{};
        if (!phone_native::resolver::read(reinterpret_cast<uintptr_t>(&container->Items), specs) ||
            !specs.data || specs.count < 0 || specs.count > 1024 || specs.capacity < specs.count) return nullptr;
        API::UObject* found = nullptr;
        bool ambiguous = false;
        auto consider = [&](FRawTArray<void*> instances) {
            if (!instances.data || instances.count < 0 || instances.count > 64 ||
                instances.capacity < instances.count) return;
            for (int i = 0; i < instances.count; ++i) {
                API::UObject* instance = nullptr;
                if (!phone_native::resolver::read(reinterpret_cast<uintptr_t>(instances.data + i), instance) ||
                    !instance || instance == found) continue;
                if (instance->get_full_name().find(L"GA_ThrowItem_C") == std::wstring::npos) continue;
                auto active = instance->get_property_data<bool>(L"bIsActive");
                auto owner = instance->get_property_data<API::UObject*>(L"OwnerCharacter");
                auto items = instance->get_property_data<FRawTArray<API::UObject*>>(L"ThrowableArray");
                if (!active || !*active || !owner || *owner != pawn || !items ||
                    !items->data || items->count <= 0 || items->count > 64 || items->capacity < items->count) continue;
                if (found) ambiguous = true;
                else found = instance;
            }
            };
        for (int i = 0; i < specs.count; ++i) {
            FGameplayAbilitySpec spec{};
            if (!phone_native::resolver::read(reinterpret_cast<uintptr_t>(specs.data + i), spec)) continue;
            if (!spec.ActiveCount) continue;
            consider(spec.NonReplicatedInstances);
            consider(spec.ReplicatedInstances);
        }
        if (ambiguous) {
            API::get()->log_error("[THROW-NATIVE] Multiple active throw instances; nothing called.");
            return nullptr;
        }
        return found;
    }
    // Optional event data is a world-space direction: "x,y,z".
    static void request(const char* data) {
        throw_direction_native::Vector direction{};
        const bool directed = data && *data;
        if (directed && !throw_direction_native::parse(data, direction)) {
            API::get()->log_error("[THROW-DIRECTION] Expected a nonzero finite vector: x,y,z. Request ignored.");
            return;
        }
        std::lock_guard<std::mutex> lock(request_mutex);
        pending_direction = direction;
        pending_directed = directed;
        pending = true;
    }
    static void tick() {
        throw_direction_native::expire();
        bool directed{};
        throw_direction_native::Vector direction{};
        {
            std::lock_guard<std::mutex> lock(request_mutex);
            if (!pending) return;
            pending = false;
            directed = pending_directed;
            direction = pending_direction;
        }
        const auto lookup_start = throw_perf::Clock::now();
        throw_direction_native::clear();
        auto ability = active_instance();
        const auto lookup_end = throw_perf::Clock::now();
        if (!ability) {
            API::get()->log_info("[THROW-NATIVE] No unique active GA_ThrowItem with a held throwable. Activate/unpin first.");
            return;
        }
        const auto release = resolve(ability);
        const auto resolve_end = throw_perf::Clock::now();
        if (!release) {
            API::get()->log_error("[THROW-NATIVE] Release callback not recognized; nothing called.");
            return;
        }
        if (directed && !throw_direction_native::arm(ability, direction)) {
            API::get()->log_error("[THROW-DIRECTION] Launch hook/layout not recognized; directed release NOT called. Use empty ThrowReleaseNative data for normal release.");
            return;
        }
        const auto arm_end = throw_perf::Clock::now();
        const auto ability_name = ability->get_full_name();
        const auto release_start = throw_perf::Clock::now();
        release(ability);
        const auto release_end = throw_perf::Clock::now();

    }
    static void clear_pending_release() {
        {
            std::lock_guard<std::mutex> lock(request_mutex);
            pending = false;
            pending_directed = false;
            pending_direction = {};
        }
        throw_direction_native::clear();
    }
} // namespace throw_release_native



namespace ability_cancel {
    static std::mutex mutex;
    static std::deque<std::wstring> requests;
    static void request(const char* name) {
        if (!name || !*name) return;
        std::string text(name);
        std::lock_guard<std::mutex> lock(mutex);
        if (requests.size() < 16) requests.emplace_back(text.begin(), text.end());
    }
    static void tick() {
        std::deque<std::wstring> work;
        { std::lock_guard<std::mutex> lock(mutex); work.swap(requests); }
        for (const auto& name : work) {
            const bool is_throw = name == L"GA_ThrowItem_C";
            if (is_throw) throw_release_native::clear_pending_release();
            auto container = get_ability_container();
            if (!container) continue;
            FRawTArray<FGameplayAbilitySpec> specs{};
            if (!phone_native::resolver::read(reinterpret_cast<uintptr_t>(&container->Items), specs) ||
                !specs.data || specs.count < 0 || specs.count > 1024 || specs.capacity < specs.count) continue;
            std::vector<API::UObject*> instances;
            auto collect = [&](const FRawTArray<void*>& list) {
                if (!list.data || list.count < 0 || list.count > 64 || list.capacity < list.count) return;
                for (int j = 0; j < list.count; ++j) {
                    API::UObject* instance{};
                    if (!phone_native::resolver::read(reinterpret_cast<uintptr_t>(list.data + j), instance) || !instance) continue;
                    bool seen = false;
                    for (auto previous : instances) if (previous == instance) seen = true;
                    if (!seen) instances.push_back(instance);
                }
                };
            // Snapshot instance pointers before cancellation can modify the spec arrays.
            for (int i = 0; i < specs.count; ++i) {
                FGameplayAbilitySpec spec{};
                if (!phone_native::resolver::read(reinterpret_cast<uintptr_t>(specs.data + i), spec) || !spec.Ability) continue;
                auto cdo = reinterpret_cast<API::UObject*>(spec.Ability);
                if (cdo->get_full_name().find(name) == std::wstring::npos) continue;
                collect(spec.NonReplicatedInstances);
                collect(spec.ReplicatedInstances);
            }
            int called = 0;
            for (auto instance : instances) {
                auto active = instance->get_property_data<bool>(L"bIsActive");
                if (!active || !*active) continue;
                auto cls = reinterpret_cast<API::UStruct*>(instance->get_class());
                auto cancel = cls->find_function(L"K2_CancelAbility");
                if (!cancel) continue;
                // Throw cancellation may be blocked while the ability holds the item.
                // Ask GAS to make this instance cancellable; never write flags/roles.
                auto cancellable = instance->get_property_data<bool>(L"bIsCancelable");
                const bool was_cancellable = cancellable && *cancellable;
                auto set_cancel = cls->find_function(L"SetCanBeCanceled");
                const bool override_cancel = is_throw && cancellable && !was_cancellable && set_cancel;
                if (override_cancel) {
                    struct { bool value; } params{ true };
                    instance->process_event(set_cancel, &params);
                }
                instance->process_event(cancel, nullptr);
                ++called;
                active = instance->get_property_data<bool>(L"bIsActive");
                const bool still_active = active && *active;
                if (override_cancel && still_active) {
                    struct { bool value; } params{ false };
                    instance->process_event(set_cancel, &params);
                }
                API::get()->log_info("[CANCEL-V2] %ls: cancel invoked; active_after=%d; made_cancellable=%d",
                    name.c_str(), still_active, override_cancel);
            }
            if (!called) API::get()->log_info("[CANCEL-V2] %ls: no cancellable active instance found; candidates=%zu",
                name.c_str(), instances.size());
        }
    }
} // namespace ability_cancel
// ---------------- Property watching ----------------
// Native accessors for spec fields reflection can't reach. One line per new field.
using SpecReader = std::string(*)(const FGameplayAbilitySpec&);
static const std::unordered_map<std::string, SpecReader>& native_spec_props() {
    static const std::unordered_map<std::string, SpecReader> m = {
        { "ReplicationKey", [](const FGameplayAbilitySpec& s) { return std::to_string(s.ReplicationKey); } },
        { "InputPressed",   [](const FGameplayAbilitySpec& s) { return std::string(s.InputPressed ? "1" : "0"); } },
        { "ActiveCount",    [](const FGameplayAbilitySpec& s) { return std::to_string((unsigned)s.ActiveCount); } },
    };
    return m;
}

enum class PropKind {
    Unknown, Int8, Int16, Int, Int64, UInt16, UInt32, UInt64,
    Byte, Float, Double, Bool, Object, Name, Str, Array
};

struct PropertyWatch {
    std::string target;          // spec name (native props) or full object name (reflected props)
    std::string property;        // bare property name, as Lua sent it
    std::wstring wtarget;
    std::wstring wproperty;
    SpecReader native = nullptr;
    int index = -1;              // native path: cached spec index
    void* ability = nullptr;     // native path: pointer compare only, never dereferenced
    API::UObject* obj = nullptr; // reflected path: resolved once, re-resolved only when a check fails
    API::FProperty* prop = nullptr;
    PropKind kind = PropKind::Unknown;
    int32_t offset = 0;
    std::string last;
    bool seen = false;           // false -> next read is always sent to Lua
    bool warned = false;         // unsupported-type log, once
};
static std::vector<PropertyWatch> g_property_watches;

// data = "target|property"
static void property_watch_add(const char* data) {
    std::string s = data;
    size_t bar = s.find('|');
    if (bar == std::string::npos || bar == 0 || bar + 1 >= s.size()) return;

    PropertyWatch w;
    w.target = s.substr(0, bar);
    w.property = s.substr(bar + 1);

    for (auto& e : g_property_watches)
        if (e.target == w.target && e.property == w.property) return;   // already watched

    w.wtarget = std::wstring(w.target.begin(), w.target.end());
    w.wproperty = std::wstring(w.property.begin(), w.property.end());

    auto& table = native_spec_props();
    auto it = table.find(w.property);
    if (it != table.end()) w.native = it->second;

    g_property_watches.push_back(std::move(w));
}

static void property_watch_clear() {
    g_property_watches.clear();
}

static PropKind kind_from_name(const std::wstring& n) {
    if (n == L"Int8Property")   return PropKind::Int8;
    if (n == L"Int16Property")  return PropKind::Int16;
    if (n == L"IntProperty")    return PropKind::Int;
    if (n == L"Int64Property")  return PropKind::Int64;
    if (n == L"UInt16Property") return PropKind::UInt16;
    if (n == L"UInt32Property") return PropKind::UInt32;
    if (n == L"UInt64Property") return PropKind::UInt64;
    if (n == L"ByteProperty" || n == L"EnumProperty") return PropKind::Byte;
    if (n == L"FloatProperty")  return PropKind::Float;
    if (n == L"DoubleProperty") return PropKind::Double;
    if (n == L"BoolProperty")   return PropKind::Bool;
    if (n == L"ObjectProperty" || n == L"ClassProperty") return PropKind::Object;
    if (n == L"NameProperty")   return PropKind::Name;
    if (n == L"StrProperty")    return PropKind::Str;
    if (n == L"ArrayProperty")  return PropKind::Array;
    return PropKind::Unknown;
}

// Resolve property type + offset once per object.
static bool resolve_property(PropertyWatch& w) {
    auto cls = w.obj->get_class();
    if (!cls) return false;
    w.prop = cls->find_property(w.wproperty);
    if (!w.prop) return false;

    auto fclass = w.prop->get_class();
    if (!fclass) return false;
    const std::wstring typeName = fclass->get_name();
    w.kind = kind_from_name(typeName);
    w.offset = w.prop->get_offset();

    if (w.kind == PropKind::Unknown) {
        if (!w.warned) {
            w.warned = true;
            API::get()->log_error("[WATCH] Unsupported property type %ls for %s.%s",
                typeName.c_str(), w.target.c_str(), w.property.c_str());
        }
        return false;
    }
    return true;
}

static bool read_reflected(const PropertyWatch& w, std::string& out) {
    auto base = (uint8_t*)w.obj;
    auto at = base + w.offset;
    switch (w.kind) {
    case PropKind::Int8:   out = std::to_string((int)*(int8_t*)at); return true;
    case PropKind::Int16:  out = std::to_string(*(int16_t*)at); return true;
    case PropKind::Int:    out = std::to_string(*(int32_t*)at); return true;
    case PropKind::Int64:  out = std::to_string(*(int64_t*)at); return true;
    case PropKind::UInt16: out = std::to_string(*(uint16_t*)at); return true;
    case PropKind::UInt32: out = std::to_string(*(uint32_t*)at); return true;
    case PropKind::UInt64: out = std::to_string(*(uint64_t*)at); return true;
    case PropKind::Byte:   out = std::to_string((unsigned)*(uint8_t*)at); return true;
    case PropKind::Float:  out = std::to_string(*(float*)at); return true;
    case PropKind::Double: out = std::to_string(*(double*)at); return true;
    case PropKind::Bool:
        out = ((API::FBoolProperty*)w.prop)->get_value_from_object(w.obj) ? "1" : "0";
        return true;
    case PropKind::Object: {
        // Pointer address: changes whenever the property points at a different object. "0" = null.
        char buf[32];
        snprintf(buf, sizeof(buf), "%llx", (unsigned long long) * (uintptr_t*)at);
        out = buf;
        return true;
    }
    case PropKind::Name: {
        auto n = ((API::FName*)at)->to_string();
        out = std::string(n.begin(), n.end());
        return true;
    }
    case PropKind::Str: {
        // FString = { wchar_t* data; int32 count (incl. terminator); int32 capacity }
        auto arr = (FRawTArray<wchar_t>*)at;
        if (!arr->data || arr->count <= 1 || arr->count > 4096) { out.clear(); return true; }
        out.clear();
        out.reserve(arr->count - 1);
        for (int i = 0; i < arr->count - 1; i++) out.push_back((char)arr->data[i]);   // ASCII
        return true;
    }
    case PropKind::Array: {
        auto arr = (FRawTArray<uint8_t>*)at;
        out = std::to_string(arr->data ? arr->count : 0);   // element count
        return true;
    }
    default: return false;
    }
}

static void property_watch_tick() {
    if (g_property_watches.empty()) return;   // nothing registered: no work at all

    FGameplayAbilitySpecContainer* container = nullptr;
    bool containerFetched = false;

    for (auto& w : g_property_watches) {
        std::string value;

        if (w.native) {
            if (!containerFetched) { container = get_ability_container(); containerFetched = true; }
            if (!container) { w.seen = false; continue; }

            auto& items = container->Items;
            if (!items.data || items.count <= 0) { w.seen = false; continue; }

            // Pointer compare only; rescan by name when the slot no longer holds our ability.
            if (!w.ability || w.index < 0 || w.index >= items.count ||
                items.data[w.index].Ability != w.ability) {
                w.index = -1;
                w.ability = nullptr;
                for (int i = 0; i < items.count; i++) {
                    auto& spec = items.data[i];
                    if (!spec.Ability || IsBadReadPtr(spec.Ability, 0x100)) continue;
                    if (((API::UObject*)spec.Ability)->get_full_name().find(w.wtarget) == std::wstring::npos) continue;
                    w.index = i;
                    w.ability = spec.Ability;
                    break;
                }
                if (w.index < 0) { w.seen = false; continue; }
            }
            value = w.native(items.data[w.index]);
        }
        else {
            if (w.obj && IsBadReadPtr(w.obj, 0x100)) { w.obj = nullptr; w.prop = nullptr; }
            if (!w.obj) {
                w.obj = API::get()->find_uobject<API::UObject>(w.wtarget);   // only when missing
                w.prop = nullptr;
            }
            if (!w.obj) { w.seen = false; continue; }
            if (!w.prop && !resolve_property(w)) { w.obj = nullptr; w.seen = false; continue; }
            if (!read_reflected(w, value)) { w.seen = false; continue; }
        }

        if (w.seen && value == w.last) continue;
        w.seen = true;
        w.last = value;

        std::string msg = w.target + "|" + w.property + "|" + value;
        API::get()->param()->functions->dispatch_lua_event("OnPropertyChanged", msg.c_str());
    }
}
// ---------------- FText helpers ----------------
// Lua can't hold FText, so text is built and passed natively.
// Lua: uevr.api:dispatch_custom_event("CallWithText", string.format("%X|SetText|%s", obj:get_address(), "Hello"))
// Works for any function with an FText parameter (SetText, K2_SetText, SetToolTipText...).
namespace text_native {
    struct FStringRaw { const wchar_t* data; int32_t count; int32_t max; };
    static constexpr size_t FTEXT_SIZE = 0x18; // UE4.27/UE5 FText

    static std::wstring widen(const std::string& s) {
        if (s.empty()) return {};
        int n = MultiByteToWideChar(CP_UTF8, 0, s.data(), (int)s.size(), nullptr, 0);
        std::wstring w(n, L'\0');
        MultiByteToWideChar(CP_UTF8, 0, s.data(), (int)s.size(), w.data(), n);
        return w;
    }

    // Builds an FText into out (FTEXT_SIZE bytes) via Conv_StringToText.
    // The text keeps one engine reference that is never released: a tiny leak per call,
    // so only call when the text actually changes, not every frame.
    static bool make_ftext(const std::wstring& str, uint8_t* out) {
        static API::UObject* lib = nullptr;
        static API::UFunction* conv = nullptr;
        if (!lib || !conv) {
            lib = API::get()->find_uobject<API::UObject>(L"KismetTextLibrary /Script/Engine.Default__KismetTextLibrary");
            conv = lib ? ((API::UStruct*)lib->get_class())->find_function(L"Conv_StringToText") : nullptr;
        }
        if (!lib || !conv) return false;

        auto inProp = conv->find_property(L"InString");
        auto retProp = conv->find_property(L"ReturnValue");
        if (!inProp || !retProp) return false;

        std::vector<uint8_t> params(conv->get_properties_size(), 0);
        FStringRaw fs{ str.c_str(), (int32_t)str.size() + 1, (int32_t)str.size() + 1 };
        memcpy(params.data() + inProp->get_offset(), &fs, sizeof(fs));
        lib->process_event(conv, params.data());
        memcpy(out, params.data() + retProp->get_offset(), FTEXT_SIZE);
        return true;
    }

    // Calls obj->fnName with text in its first FText parameter.
    static bool call_with_text(API::UObject* obj, const std::wstring& fnName, const std::wstring& text) {
        auto fn = ((API::UStruct*)obj->get_class())->find_function(fnName.c_str());
        if (!fn) return false;

        API::FProperty* textParam = nullptr;
        for (auto field = fn->get_child_properties(); field; field = field->get_next()) {
            auto fieldClass = field->get_class();
            if (fieldClass && fieldClass->get_name() == L"TextProperty") { textParam = (API::FProperty*)field; break; }
        }
        if (!textParam) return false;

        uint8_t ftext[FTEXT_SIZE]{};
        if (!make_ftext(text, ftext)) return false;

        std::vector<uint8_t> params(fn->get_properties_size(), 0);
        memcpy(params.data() + textParam->get_offset(), ftext, FTEXT_SIZE);
        obj->process_event(fn, params.data());
        return true;
    }

    struct Request { uintptr_t obj; std::wstring fn; std::wstring text; };
    static std::mutex mutex;
    static std::deque<Request> requests;

    // data = "HEXADDRESS|FunctionName|text" (text may contain '|')
    static void request(const char* data) {
        std::string s = data;
        size_t a = s.find('|');
        size_t b = a == std::string::npos ? a : s.find('|', a + 1);
        if (b == std::string::npos) return;
        uintptr_t address = std::strtoull(s.substr(0, a).c_str(), nullptr, 16);
        if (!address) return;
        std::lock_guard<std::mutex> lock(mutex);
        if (requests.size() < 64)
            requests.push_back({ address, widen(s.substr(a + 1, b - a - 1)), widen(s.substr(b + 1)) });
    }

    static void tick() {
        std::deque<Request> work;
        { std::lock_guard<std::mutex> lock(mutex); work.swap(requests); }
        for (auto& r : work) {
            auto obj = reinterpret_cast<API::UObject*>(r.obj);
            if (!API::UObjectHook::exists(obj)) continue; // widget died since Lua sent it
            if (!call_with_text(obj, r.fn, r.text))
                API::get()->log_error("[TEXT] %ls: no function or no FText parameter", r.fn.c_str());
        }
    }
} // namespace text_native

class FPFixPlugin : public uevr::Plugin {
public:
    FPFixPlugin() = default;
    void on_dllmain() override {}

    void on_pre_engine_tick(API::UGameEngine* engine, float delta) override {
        UpdatePawnReady();
        rerestrict_tick();
        phone_native::tick(delta);
        ability_cancel::tick();
        throw_release_native::tick();
        property_watch_tick();
        text_native::tick();
    }

    void on_initialize() override {
        uintptr_t base =
            reinterpret_cast<uintptr_t>(GetModuleHandleA(nullptr));

        API::get()->log_info("PD3VRFix initialized");
    }

    void on_custom_event(const char* event_name, const char* event_data) override {
        if (!event_name) return;
        if (!event_data) event_data = "";

        // Fast paths: no logging, no string copies, no if-chain.
        if (strcmp(event_name, "WatchProperty") == 0) { property_watch_add(event_data); return; }
        if (strcmp(event_name, "ClearPropertyWatches") == 0) { property_watch_clear(); return; }
        if (strcmp(event_name, "CallWithText") == 0) { text_native::request(event_data); return; }

        std::string name = event_name;
        API::get()->log_info("event: %s | data: %s", event_name, event_data);

        if (name == "Restrict") {
            std::string data = event_data;

            size_t delim = data.find('|');
            if (delim == std::string::npos)
                return;

            std::string tableStr = data.substr(0, delim);
            std::string paramsStr = data.substr(delim + 1);
            bool disable = paramsStr == "true";

            std::vector<std::wstring> abilities;
            std::stringstream ss(tableStr);
            std::string token;
            while (std::getline(ss, token, ',')) {
                if (!token.empty())
                    abilities.push_back(std::wstring(token.begin(), token.end()));
            }



            set_abilities_level(abilities, disable);
            API::get()->log_info("Restrict: disable=%d, count=%zu", disable, abilities.size());
        }
        else if (name == "ThrowReleaseNative") {
            throw_release_native::request(event_data);
        }
        else if (name == "ThrowableInput") {
            phone_native::request_throwable(event_data);
        }
        else if (name == "ToolInput" || name == "PhoneWidgetTap" || name == "PhoneTap") {
            phone_native::request(event_data);
        }
        else if (name == "Cleanup") {
            // Restore all saved states before clearing
            auto container = get_ability_container();
            if (container) {
                auto& items = container->Items;
                for (int i = 0; i < items.count; i++) {
                    auto& spec = items.data[i];
                    if (!spec.Ability) continue;

                    auto abilityObj = (API::UObject*)spec.Ability;
                    std::wstring fullName = abilityObj->get_full_name();

                    auto it = g_saved_ability_states.find(fullName);
                    if (it != g_saved_ability_states.end()) {
                        spec.Handle.Handle = it->second.Handle;
                        spec.InputID = it->second.InputID;
                        API::get()->log_info("Cleanup restored: %ls Handle=%d", fullName.c_str(), it->second.Handle);
                    }
                }
            }
            g_saved_ability_states.clear();
            g_pending_rerestrict.clear();
            API::get()->log_info("Cleanup: saved states restored and cleared");
        }
        else if (name == "EndReloadAbility") {
            std::string data =
                (event_data && *event_data) ? event_data : "GA_Reload";

            std::wstring wAbilityName(data.begin(), data.end());

            end_existing_ability_instance(wAbilityName);
        }
        else if (name == "ResetReloadCycleNative") {
            reset_reload_cycle_native();
        }
        else if (name == "ActivateAbility") {
            std::string data = event_data;
            std::wstring wAbilityName(data.begin(), data.end());

            auto container = get_ability_container();
            if (!container) {
                return;
            }

            auto& items = container->Items;

            for (int i = 0; i < items.count; i++) {
                auto& spec = items.data[i];
                if (!spec.Ability) continue;

                if (IsBadReadPtr(spec.Ability, 0x100)) continue;

                auto abilityObj = (API::UObject*)spec.Ability;
                std::wstring fullName = abilityObj->get_full_name();

                if (fullName.find(wAbilityName) == std::wstring::npos) continue;

                auto it = g_saved_ability_states.find(fullName);
                bool wasDisabled = it != g_saved_ability_states.end();

                bool isAnyInstanceActive = false;
                auto checkInstances = [&](const FRawTArray<void*>& instanceList) {
                    if (!instanceList.data) return;
                    for (int instanceIndex = 0; instanceIndex < instanceList.count; instanceIndex++) {
                        auto instance = (API::UObject*)instanceList.data[instanceIndex];
                        if (!instance) continue;
                        auto isActive = instance->get_property_data<bool>(L"bIsActive");
                        if (isActive && *isActive) isAnyInstanceActive = true;
                    }
                    };
                checkInstances(spec.NonReplicatedInstances);
                checkInstances(spec.ReplicatedInstances);
                API::get()->log_info("[ACTIVATE] %ls wasDisabled=%d ActiveCount=%u instanceActive=%d",
                    fullName.c_str(), wasDisabled, (unsigned)spec.ActiveCount, isAnyInstanceActive);

                if (wasDisabled) {
                    spec.Handle.Handle = it->second.Handle;
                    spec.ActiveCount = 0;
                }

                activate_ability(wAbilityName);

                if (wasDisabled) {
                    if (spec.ActiveCount > 0) {
                        g_pending_rerestrict.push_back(fullName); // re-restrict after it ends
                    }
                    else {
                        spec.Handle.Handle = 0; // activation failed, restrict right away
                    }
                }

                break;
            }
        }
        else if (name == "CancelAbility") {
            ability_cancel::request(event_data);
        }
    }
};


std::unique_ptr<FPFixPlugin> g_plugin{ new FPFixPlugin() };