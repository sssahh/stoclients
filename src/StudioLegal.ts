// A deterministic draft builder for the STOCLIENTS booking flow only.
// Operator-specific facts are supplied and confirmed by the studio; no legal facts are guessed.
export type LegalIdentityValues={entityType:'ip'|'company'|'self-employed';name:string;inn:string;registration:string;address:string;email:string;phone:string};
export type RetentionMode='afterBooking'|'whileStudioActive';
export type SharedStudioValues={retentionMode:RetentionMode;retentionDays:string;storage:string;security:string};
export type SharedStudioDefaults=SharedStudioValues & {platformVersion:string};
export type StudioLegalFacts={mode:'automatic'|'manual';retentionMode?:RetentionMode;retentionDays:string;storage:string;recipients:'unconfirmed'|'none'|'other';recipientDetails:string;crossBorder:'unconfirmed'|'none'|'other';crossBorderDetails:string;security:string;bookingRules:string};
export type LegalTexts={policy:string;consent:string;terms:string};
export const emptyStudioFacts=():StudioLegalFacts=>({mode:'automatic',retentionMode:'afterBooking',retentionDays:'',storage:'',recipients:'unconfirmed',recipientDetails:'',crossBorder:'unconfirmed',crossBorderDetails:'',security:'',bookingRules:'Для переноса или отмены записи клиент обращается в студию по телефону или электронной почте. Если студия не может принять клиента в согласованное время, она связывается с ним для уточнения записи.'});
export const blankLegalTexts:LegalTexts={policy:'',consent:'',terms:''};
const clean=(value:string)=>value.trim();
const hasText=(value:string,min=4)=>typeof value==='string'&&value.trim().length>=min&&!/\[[^\]\n]+\]|\{\{[^}]+\}\}|TODO|ЗАПОЛНИТЬ/iu.test(value);
export function validRetention(mode:RetentionMode|undefined,days:string){
 return /^\d{1,5}$/.test(days)&&Number(days)>=1&&Number(days)<=(mode==='whileStudioActive'?30:36500);
}
export function sharedStudioIssues(f:SharedStudioValues):string[]{
 const issues:string[]=[];
 if(!validRetention(f.retentionMode,f.retentionDays))issues.push('Допустимый срок хранения');
 if(!hasText(f.storage,8)||f.storage.length>1200)issues.push('Расположение баз, резервных копий и выгрузок');
 if(!hasText(f.security,8)||f.security.length>1500)issues.push('Меры защиты и порядок удаления');
 return issues;
}
// Only extract clearly delimited text from the STOCLIENTS policy template. No guessed facts.
export function extractSharedStudioValues(policy:string):SharedStudioValues{
 const section=(n:number)=>policy.match(new RegExp('(?:^|\\n)\\s*'+n+'\\.\\s*([\\s\\S]*?)(?=\\n\\s*\\d+\\.\\s|$)'))?.[1]?.trim()||'';
 const storage=section(5).match(/^Место хранения баз данных:\s*([\s\S]+?)\s*Сроки и порядок уничтожения или обезличивания:/iu)?.[1]?.trim()||'';
 const security=section(7).match(/^Защита:\s*([\s\S]+?)(?:\s*Рекламные рассылки не входят в цели настоящего документа\.?$|$)/iu)?.[1]?.trim()||'';
 return {retentionMode:'whileStudioActive',retentionDays:'30',storage:hasText(storage,8)&&storage.length<=1200?storage:'',security:hasText(security,8)&&security.length<=1500?security:''};
}
export function mergeStudioDefaults(f:StudioLegalFacts,defaults?:SharedStudioDefaults|null):StudioLegalFacts{
 if(!defaults)return f;
 return {...f,...(!f.retentionDays.trim()?{retentionMode:defaults.retentionMode,retentionDays:defaults.retentionDays}:{}),storage:f.storage.trim()?f.storage:defaults.storage,security:f.security.trim()?f.security:defaults.security};
}
function identityReady(d:LegalIdentityValues){return hasText(d.name)&&hasText(d.address,5)&&/^\S+@\S+\.\S+$/.test(d.email)&&d.phone.trim().length>=6&&(d.entityType==='company'?/^\d{10}$/.test(d.inn)&&/^\d{13}$/.test(d.registration):/^\d{12}$/.test(d.inn)&&(d.entityType==='ip'?/^\d{15}$/.test(d.registration):!d.registration||/^\d{15}$/.test(d.registration)))}
function registration(d:LegalIdentityValues){return d.registration?', '+(d.entityType==='company'?'ОГРН ':'ОГРНИП ')+d.registration:''}
const identity=(d:LegalIdentityValues)=>`${clean(d.name)}, ИНН ${clean(d.inn)}${registration(d)}, адрес для связи: ${clean(d.address)}, электронная почта: ${clean(d.email)}, телефон: ${clean(d.phone)}`;
export function studioLegalIssues(d:LegalIdentityValues,f:StudioLegalFacts,provider?:LegalIdentityValues):string[]{
 const issues:string[]=[];
 if(!identityReady(d))issues.push('Полные юридические реквизиты студии');
 if(!provider||!identityReady(provider))issues.push('Опубликованные реквизиты поставщика STOCLIENTS');
 if(!validRetention(f.retentionMode,f.retentionDays))issues.push('Фактический срок хранения записей');
 if(!hasText(f.storage,8))issues.push('Размещение баз данных, резервных копий и выгрузок');
 if(f.recipients==='unconfirmed'||(f.recipients==='other'&&!hasText(f.recipientDetails,8)))issues.push('Сведения о дополнительных получателях данных');
 if(f.crossBorder==='unconfirmed'||(f.crossBorder==='other'&&!hasText(f.crossBorderDetails,8)))issues.push('Сведения о трансграничной передаче');
 if(!hasText(f.security,8))issues.push('Фактические меры защиты и порядок удаления');
 if(!hasText(f.bookingRules,8))issues.push('Порядок подтверждения, изменения и отмены записи');
 return issues;
}
export function buildStudioLegal(d:LegalIdentityValues,f:StudioLegalFacts,provider?:LegalIdentityValues):LegalTexts|null{
 if(studioLegalIssues(d,f,provider).length||!provider)return null;
 const studio=identity(d),vendor=identity(provider),email=clean(d.email),phone=clean(d.phone);
 const retention=f.retentionMode==='whileStudioActive'?`Сведения о записях могут храниться в период работы студии в STOCLIENTS только пока сохраняется законная цель обработки, в необходимом для неё объёме. При прекращении цели или законного основания обработка прекращается и сведения уничтожаются раньше, в установленные законом сроки. При удалении студии оставшиеся сведения уничтожаются не позднее ${Number(f.retentionDays)} календарных дней, если закон не требует или не допускает их дальнейшего хранения на ином основании.`:`Сведения для организации записи хранятся до её выполнения или отмены, а затем не дольше ${Number(f.retentionDays)} календарных дней после этого события, если иной законный срок не требуется для отдельной цели или в силу закона.`;
 const processors=`Поставщик программы STOCLIENTS: ${vendor}. Он обеспечивает техническую работу сервиса (получение, запись, хранение, предоставление доступа студии и предусмотренное договором удаление сведений) по поручению оператора и в пределах договора. ${f.recipients==='none'?'Иные получатели по данной цели студией не привлекаются; раскрытие уполномоченным органам возможно в установленных законом случаях.':'Дополнительные получатели, их роли и действия: '+clean(f.recipientDetails)+'.'}`;
 const transfer=f.crossBorder==='none'?'В рамках описанной обработки трансграничная передача персональных данных не осуществляется.':'Сведения о трансграничной передаче, получателях и основаниях: '+clean(f.crossBorderDetails)+'.';
 const categories='имя, номер телефона, указанные клиентом сведения об автомобиле, выбранные услуги, дата и время записи, её состояние и сведения об оплате, фиксируемые студией при завершении работ';
 const bookingCategories='имя, номер телефона, указанные клиентом сведения об автомобиле, выбранные услуги, дата и время записи и её состояние';
 const actions='сбор, ввод и запись в систему, систематизация, хранение, извлечение и использование, уточнение, предоставление доступа уполномоченным лицам, ограничение обработки, удаление и уничтожение';
 return {
  policy:[
   `1. Оператор и область действия. ${studio}. Настоящая политика относится к обработке сведений клиентов и лиц, обращающихся за записью через STOCLIENTS. Она не устанавливает правила обработки по иным самостоятельным направлениям деятельности студии.`,
   `2. Цели и состав сведений. Для организации и сопровождения записи, связи с клиентом, согласования выбранных услуг, оказания работ и необходимого учёта обрабатываются: ${categories}. Сведения об оплате, если они фиксируются в программе, используются для учёта исполненных заказов; банковские карты через форму записи не собираются. Реклама не входит в эти цели.`,
   '3. Основания. Для обработки в целях записи используется отдельное согласие в предусмотренных законом случаях. Когда обработка объективно необходима для заключения или исполнения договора с субъектом (либо в его интересах в случаях, предусмотренных законом), применяется соответствующее основание. При выполнении обязательных требований законодательства обрабатывается только необходимый объём данных. Применяются соответствующие положения пунктов 1, 2 и 5 части 1 статьи 6 Федерального закона № 152-ФЗ. Поручение обработки оформляется согласно части 3 указанной статьи.',
   `4. Способы и участники. Обработка с использованием средств автоматизации предусматривает следующие действия: ${actions}. Доступ предоставляется только по назначению. ${processors}`,
   `5. Размещение и передача. ${clean(f.storage)}. ${transfer}`,
   `6. Сроки и прекращение обработки. ${retention} Если предусмотрено хранение для другой законной цели (например, выполнение обязательных требований к учёту), данные отделяются от текущей записи и сохраняются только в необходимом объёме. Когда основания прекращаются, оператор организует прекращение обработки и уничтожение данных, в том числе у привлекаемых обработчиков и в резервных копиях, в порядке и сроки, предусмотренные законом.`,
   `7. Защита. В программе предусмотрены аутентификация и разграничение прав доступа. Фактически применяемые при описанной обработке меры и порядок удаления: ${clean(f.security)}.`,
   `8. Права и обращения. Субъект может запросить информацию об обработке, уточнение, ограничение или прекращение обработки и уничтожение данных в предусмотренных законом случаях, а также отозвать согласие. Обращения направляются на ${email} или по указанному выше адресу. Для ответа оператор проверяет полномочия заявителя. Субъект вправе обратиться в уполномоченный орган или суд.`
  ].join('\n\n'),
  consent:[
   `Я даю оператору (${studio}) отдельное согласие на обработку сведений, предоставленных для записи через STOCLIENTS: ${bookingCategories}.`,
   'Цель: организация и сопровождение записи, связь со мной для подтверждения и уточнения условий, в том числе изменения или отмены записи. Согласие не распространяется на рекламные рассылки или иные самостоятельные цели.',
   `Допускаемые действия: ${actions}. Обработка выполняется с применением средств автоматизации.`,
   `Привлекаемые по поручению лица: ${processors} ${transfer}`,
   `${f.retentionMode==='whileStudioActive'?'Согласие действует до достижения указанной цели, удаления студии из STOCLIENTS или отзыва согласия, в зависимости от того, какое событие наступит раньше.':'Согласие действует в период организации и сопровождения записи до её выполнения или отмены и в пределах '+Number(f.retentionDays)+' календарных дней после этого события либо до отзыва, если он поступит раньше.'} Отозвать согласие можно по электронной почте ${email} или по указанному выше адресу. Оператор прекращает обработку на основании согласия и организует уничтожение данных в сроки, предусмотренные законом, если не существует другого законного основания для продолжения обработки.`,
   'Я ознакомился с политикой обработки данных и понимаю, для чего предоставляю сведения. Предоставление согласия осуществляется отдельно от ознакомления с условиями записи.'
  ].join('\n\n'),
  terms:[
   `1. Исполнитель: ${studio}. STOCLIENTS предоставляет техническую возможность передать сведения для записи. Услуги по автомобилю оказывает студия, а не поставщик программы.`,
   '2. Запись. Клиент выбирает необходимые услуги, дату и свободное время и отправляет сведения. Студия связывается с клиентом, если необходимо подтвердить или изменить параметры записи. Состав и условия работ согласуются с исполнителем.',
   '3. Стоимость и оплата. Точная стоимость отображается, если она установлена для выбранной услуги. При пометках «от» и «по согласованию» окончательные объём, стоимость и условия работ согласуются с клиентом до начала соответствующих работ. Онлайн-оплата через форму записи STOCLIENTS не предусмотрена; порядок оплаты непосредственно исполнителю согласуется отдельно.',
   `4. Подтверждение, изменение, отмена и обслуживание. ${clean(f.bookingRules)}.`,
   `5. Претензии, информация о работах и гарантии. Обращения принимает исполнитель по электронной почте ${email}, телефону ${phone} или официальному адресу, указанному в разделе 1. Договорённости о работах и гарантиях оформляются исполнителем с учётом обязательных требований закона. Настоящие условия не ограничивают права потребителей, предоставленные законодательством.`
  ].join('\n\n')
 };
}
